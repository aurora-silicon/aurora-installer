#include "account-token.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <uuid/uuid.h>

typedef CFTypeRef (*ODSessionCreateFn)(CFAllocatorRef, CFDictionaryRef, CFErrorRef *);
typedef CFTypeRef (*ODNodeCreateWithNameFn)(CFAllocatorRef, CFTypeRef, CFStringRef, CFErrorRef *);
typedef CFTypeRef (*ODNodeCustomFunctionFn)(CFTypeRef, CFStringRef, CFTypeRef, CFErrorRef *);

static void set_error(char *error, long capacity, const char *message)
{
    if (!error || capacity <= 0)
        return;
    if (!message)
        message = "The first Secure Access Token couldn't be created.";
    long length = (long)strlen(message);
    if (length >= capacity)
        length = capacity - 1;
    memcpy(error, message, (size_t)length);
    error[length] = '\0';
}

static void set_dlopen_error(char *error, long capacity, const char *prefix)
{
    const char *detail = dlerror();
    char message[512];
    if (detail && detail[0])
        snprintf(message, sizeof(message), "%s: %s", prefix, detail);
    else
        snprintf(message, sizeof(message), "%s.", prefix);
    set_error(error, capacity, message);
}

static void set_cf_error(char *error, long capacity, const char *prefix, CFErrorRef failure)
{
    char description[256] = {0};
    char domain[128] = {0};
    long code = 0;
    if (failure) {
        code = (long)CFErrorGetCode(failure);
        CFStringRef text = CFErrorCopyDescription(failure);
        if (text) {
            CFStringGetCString(text, description, sizeof(description), kCFStringEncodingUTF8);
            CFRelease(text);
        }
        CFStringRef name = CFErrorGetDomain(failure);
        if (name)
            CFStringGetCString(name, domain, sizeof(domain), kCFStringEncodingUTF8);
    }
    char message[512];
    if (failure && description[0])
        snprintf(message, sizeof(message), "%s: %s [%s %ld]", prefix, description,
                 domain[0] ? domain : "OpenDirectory", code);
    else if (failure)
        snprintf(message, sizeof(message), "%s: OpenDirectory error %ld [%s]", prefix, code,
                 domain[0] ? domain : "OpenDirectory");
    else
        snprintf(message, sizeof(message), "%s.", prefix);
    set_error(error, capacity, message);
}

static void *load_od_symbol(void *framework, const char *name, const char **missing)
{
    dlerror();
    void *symbol = dlsym(framework, name);
    if (!symbol && missing && !*missing)
        *missing = name;
    return symbol;
}

/* The OpenDirectory PlistFile module owns the native first-owner handoff:
 * it creates the Secure Access Token, the APFS unlock record, and, when the
 * volume has no AKS owner yet, a LocalPolicy carrying the first unlock
 * verifier. The module depends on host symbols exported only by
 * opendirectoryd, so loading its bundle directly fails dyld symbol lookup.
 * Open a session against the target account database instead and invoke the
 * module's SecureTokenSupport custom function inside opendirectoryd; its
 * node configuration gets the target path as Secure-Access-Verifier-Path. */
int aurora_create_first_sep_credential(const char *node_path, const char *username,
                                       const char *uuid_text, const unsigned char *password,
                                       long password_size, char *error, long error_capacity)
{
    if (error && error_capacity > 0)
        error[0] = '\0';
    if (!node_path || !node_path[0] || !username || !username[0] || !uuid_text || !password ||
        password_size <= 0 || password_size > 8192) {
        set_error(error, error_capacity, "The first owner credential input is invalid.");
        return -1;
    }
    uuid_t user;
    if (uuid_parse(uuid_text, user) != 0) {
        set_error(error, error_capacity, "The first owner identity isn't a UUID.");
        return -1;
    }
    int status = -1;
    void *framework = NULL;
    CFStringRef node_path_string = NULL;
    CFStringRef username_string = NULL;
    CFStringRef uuid_string = NULL;
    CFStringRef password_string = NULL;
    CFMutableDictionaryRef options = NULL;
    CFMutableDictionaryRef payload = NULL;
    CFTypeRef session = NULL;
    CFTypeRef node = NULL;
    CFTypeRef result = NULL;
    CFErrorRef failure = NULL;

    framework = dlopen("/System/Library/Frameworks/OpenDirectory.framework/OpenDirectory",
                       RTLD_NOW | RTLD_LOCAL);
    if (!framework) {
        set_dlopen_error(error, error_capacity,
                         "The OpenDirectory framework isn't available in this recoveryOS");
        goto done;
    }
    const char *missing = NULL;
    ODSessionCreateFn create_session =
        (ODSessionCreateFn)load_od_symbol(framework, "ODSessionCreate", &missing);
    ODNodeCreateWithNameFn create_node =
        (ODNodeCreateWithNameFn)load_od_symbol(framework, "ODNodeCreateWithName", &missing);
    ODNodeCustomFunctionFn custom_function =
        (ODNodeCustomFunctionFn)load_od_symbol(framework, "ODNodeCustomFunction", &missing);
    CFStringRef *local_path_symbol =
        (CFStringRef *)load_od_symbol(framework, "kODSessionLocalPath", &missing);
    if (missing || !create_session || !create_node || !custom_function || !local_path_symbol ||
        !*local_path_symbol) {
        char message[512];
        if (missing)
            snprintf(message, sizeof(message), "The OpenDirectory framework is missing %s.", missing);
        else
            snprintf(message, sizeof(message),
                     "The OpenDirectory framework doesn't expose the local account database session options.");
        set_error(error, error_capacity, message);
        goto done;
    }
    CFStringRef local_path_key = *local_path_symbol;

    node_path_string =
        CFStringCreateWithCString(kCFAllocatorDefault, node_path, kCFStringEncodingUTF8);
    username_string =
        CFStringCreateWithCString(kCFAllocatorDefault, username, kCFStringEncodingUTF8);
    uuid_string = CFStringCreateWithCString(kCFAllocatorDefault, uuid_text, kCFStringEncodingUTF8);
    password_string =
        CFStringCreateWithBytes(kCFAllocatorDefault, password, (CFIndex)password_size,
                                kCFStringEncodingUTF8, false);
    if (!node_path_string || !username_string || !uuid_string || !password_string) {
        set_error(error, error_capacity, "The first owner credential couldn't be prepared.");
        goto done;
    }
    options = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                        &kCFTypeDictionaryValueCallBacks);
    payload = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                        &kCFTypeDictionaryValueCallBacks);
    if (!options || !payload) {
        set_error(error, error_capacity, "The first owner credential couldn't be prepared.");
        goto done;
    }
    CFDictionarySetValue(options, local_path_key, node_path_string);
    CFDictionarySetValue(payload, CFSTR("Enabled"), kCFBooleanTrue);
    CFDictionarySetValue(payload, CFSTR("Recordname"), username_string);
    CFDictionarySetValue(payload, CFSTR("Password"), password_string);
    CFDictionarySetValue(payload, CFSTR("UUID"), uuid_string);

    session = create_session(kCFAllocatorDefault, options, &failure);
    if (!session || failure) {
        set_cf_error(error, error_capacity,
                     "OpenDirectory couldn't open the target account database", failure);
        if (failure) {
            CFRelease(failure);
            failure = NULL;
        }
        goto done;
    }
    node = create_node(kCFAllocatorDefault, session, CFSTR("/Local/Default"), &failure);
    if (!node || failure) {
        set_cf_error(error, error_capacity, "OpenDirectory couldn't open the target local node",
                     failure);
        if (failure) {
            CFRelease(failure);
            failure = NULL;
        }
        goto done;
    }
    result = custom_function(node, CFSTR("SecureTokenSupport"), payload, &failure);
    if (failure) {
        set_cf_error(error, error_capacity,
                     "OpenDirectory refused the first Secure Access Token handoff", failure);
        CFRelease(failure);
        failure = NULL;
        goto done;
    }
    status = 0;

done:
    if (failure)
        CFRelease(failure);
    if (result)
        CFRelease(result);
    if (node)
        CFRelease(node);
    if (session)
        CFRelease(session);
    if (payload)
        CFRelease(payload);
    if (options)
        CFRelease(options);
    if (password_string)
        CFRelease(password_string);
    if (uuid_string)
        CFRelease(uuid_string);
    if (username_string)
        CFRelease(username_string);
    if (node_path_string)
        CFRelease(node_path_string);
    if (framework)
        dlclose(framework);
    return status;
}
