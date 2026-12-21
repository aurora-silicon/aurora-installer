#ifndef AURORA_ACCOUNT_TOKEN_H
#define AURORA_ACCOUNT_TOKEN_H
/* Creates the first SEP credential (Secure Access Token and LocalPolicy
 * unlock record) for the named APFS volume owner whose local node is mounted
 * at node_path. Returns 0 on success; on failure -1 and a short message in
 * error. */
int aurora_create_first_sep_credential(const char *node_path, const char *username,
                                       const char *uuid_text, const unsigned char *password,
                                       long password_size, char *error, long error_capacity);
#endif
