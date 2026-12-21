#include "account-token.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <uuid/uuid.h>

typedef CFTypeRef (*ODPasswordCreateFn)(CFAllocatorRef, CFTypeRef, uint32_t, CFTypeRef);
typedef void *(*CreateContextFn)(CFStringRef, int);
typedef int (*ContextValidFn)(void *);
typedef int (*CreateFirstFn)(const unsigned char *, CFTypeRef, void *);
typedef void (*DestroyContextFn)(void *);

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

/* The OpenDirectory PlistFile module owns the native first-owner handoff:
 * it creates the Secure Access Token, the APFS unlock record, and, when the
 * volume has no AKS owner yet, a LocalPolicy carrying the first unlock
 * verifier. Its context is the target Data volume's local node, so the token
 * is written there and the boot-policy update names the booted group. */
int aurora_create_first_sep_credential(const char *node_path, const char *uuid_text,
                                       const unsigned char *password, long password_size,
                                       char *error, long error_capacity)
{
    if (error && error_capacity > 0)
        error[0] = '\0';
    if (!node_path || !uuid_text || !password || password_size <= 0 || password_size > 8192) {
        set_error(error, error_capacity, "The first owner credential input is invalid.");
        return -1;
    }
    uuid_t user;
    if (uuid_parse(uuid_text, user) != 0) {
        set_error(error, error_capacity, "The first owner identity isn't a UUID.");
        return -1;
    }
    char first_load_error[384] = {0};
    void *library = dlopen(
        "/System/Library/OpenDirectory/Modules/PlistFile.bundle/Contents/MacOS/PlistFile",
        RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        const char *message = dlerror();
        if (message)
            snprintf(first_load_error, sizeof(first_load_error), "%s", message);
        library = dlopen("/System/Library/OpenDirectory/Modules/PlistFile.bundle/PlistFile",
                         RTLD_NOW | RTLD_LOCAL);
    }
    if (!library) {
        const char *message = dlerror();
        const char *detail = first_load_error[0] ? first_load_error : message;
        if (!detail)
            detail = "";
        char explanation[512];
        snprintf(explanation, sizeof(explanation),
                 "The native Secure Token library isn't available in this recoveryOS%s%s",
                 detail[0] ? ": " : ".", detail);
        set_error(error, error_capacity, explanation);
        return -1;
    }
    ODPasswordCreateFn create_password = (ODPasswordCreateFn)dlsym(library, "ODPasswordCreate");
    CreateContextFn create_context = (CreateContextFn)dlsym(library, "sepCredential_create_context");
    ContextValidFn context_valid = (ContextValidFn)dlsym(library, "sepCredential_context_is_valid");
    CreateFirstFn create_first =
        (CreateFirstFn)dlsym(library, "sepCredential_create_first_user_credential");
    DestroyContextFn destroy_context =
        (DestroyContextFn)dlsym(library, "sepCredential_destroy_context");
    int result = -1;
    CFStringRef path = NULL;
    CFDataRef password_data = NULL;
    CFTypeRef password_object = NULL;
    void *context = NULL;
    if (!create_password || !create_context || !context_valid || !create_first ||
        !destroy_context) {
        set_error(error, error_capacity, "The native Secure Token library is incomplete.");
        goto done;
    }
    path = CFStringCreateWithCString(kCFAllocatorDefault, node_path, kCFStringEncodingUTF8);
    password_data = CFDataCreate(kCFAllocatorDefault, password, (CFIndex)password_size);
    if (!path || !password_data) {
        set_error(error, error_capacity, "The first owner credential couldn't be prepared.");
        goto done;
    }
    context = create_context(path, 1);
    if (!context || !context_valid(context)) {
        set_error(error, error_capacity,
                  "The target Data volume's local node isn't usable for a Secure Access Token.");
        goto done;
    }
    password_object = create_password(kCFAllocatorDefault, password_data, 0, NULL);
    if (!password_object) {
        set_error(error, error_capacity,
                  "The owner password couldn't be prepared for the Secure Access Token.");
        goto done;
    }
    if (!create_first(user, password_object, context)) {
        set_error(error, error_capacity,
                  "The native Secure Access Token and local boot policy couldn't be created.");
        goto done;
    }
    result = 0;
done:
    if (password_object)
        CFRelease(password_object);
    if (password_data)
        CFRelease(password_data);
    if (path)
        CFRelease(path);
    if (context && destroy_context)
        destroy_context(context);
    dlclose(library);
    return result;
}
