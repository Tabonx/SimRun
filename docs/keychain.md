# Keychain

The four `SecItem` functions work for passwords, keys, certificates and identities, over a property list that nothing encrypts and
nothing guards. The runtime's securityd isn't used for apps: it serves only clients with entitlements it can read, and fails
SkyRoom's with -34018. An encrypted database couldn't be inspected either.

## The store (`app/keychain/keychain.m`)

- `Library/Keychains/skyroom-keychain.plist` in `SKYROOM_SHARED`: one for all default profiles, one for each other. The format is in
  `include/keychain.h`. Every call locks the file, reads it, and replaces it atomically, so edits by hand and in the inspector's
  tab Data apply at once.
- An attribute missing in the item equals an empty one. Unset `kSecAttrSynchronizable` matches only items that don't sync, as on
  iOS.
- Uniqueness is per class within an access group and sync state, on add and on update.
- **Access groups** come from `__TEXT,__entitlements` or the code signature: `keychain-access-groups`, `application-identifier`,
  app groups, then the bundle ID. That last is the only one of a converted device build, which has no entitlements. Any group may
  be named without an entitlement.
- Keys and certificates are kept as their external representation. An identity is a certificate and the private key whose
  application label is its public key hash.
- `SecKeyCreateRandomKey` with `kSecAttrIsPermanent` adds the key from inside Security.framework, a call that interposing can't
  catch. So it is interposed as well, and so is `SecKeyGeneratePair`.

## Not supported

- Access control: no Face ID, no passcode, `LAContext` is never asked. `kSecAttrAccessible` is kept but means nothing.
- Keys that can't be exported (`errSecParam`), such as those of the Secure Enclave.
- iCloud Keychain, shared web credentials and AutoFill.
