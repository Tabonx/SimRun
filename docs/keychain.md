# Keychain — a fake, plaintext keychain

**Status: working.** `SecItemAdd` / `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete` work in every sim app,
for generic and internet passwords, keys, certificates and identities. Nothing is encrypted and nothing is checked:
items live in a property list in SimRun's data directory, and the tab **Data** in the inspector of an app's run (⌥⌘E) lists the app's.
Each other [profile](architecture.md#data-containers) has a keychain of its own.

```bash
make tests && build/bin/simrun run build/tests/kctest            # self-test (leaves a "demo" item behind)
build/bin/simrun run build/tests/kctest set alice hunter2        # store / read / list / delete a generic password
build/bin/simrun run build/tests/kctest get alice
build/bin/simrun run build/tests/kctest list
build/bin/simrun run build/tests/kctest rm alice
KEYCHAIN_VERBOSE=1 build/bin/simrun run …                        # trace every SecItem call, the store and access groups
```

## Why not the real one

The runtime's `securityd` does run under simns, but it serves only clients whose entitlements name an
`application-identifier` / `keychain-access-groups`, and it reads them in a way SimRun's processes don't satisfy: every
SecItem call — and every permanent key generation — fails with **-34018** (`errSecMissingEntitlement`). Real keychain
storage is also an encrypted SQLite database nobody can inspect. Daemons such as `locationd` keep their keys there. simns
gives each iOS version a database of its own (`data/Library/SimRun/securityd/<build>`), because an older securityd marks
a newer one's as corrupt.

## SimRun's version

```
app process
  SecItem*() ──interposed──▶ keychain module ─flock + read/modify/write──▶ data/Library/Keychains/simrun-keychain.plist
  SecKeyCreateRandomKey()                                                        ▲ same lock
  SecKeyGeneratePair()                                         SimRun.app: the tab Data (inspector/data.m)
```

- **The keychain module** (`src/sim/shims/app/keychain/keychain.m`, in app.dylib) interposes the four SecItem functions and
  implements their semantics over the store; securityd is never contacted.
  - Store: `Library/Keychains/simrun-keychain.plist` in `SIMRUN_SHARED`, mode 0600. That is the shared data directory
    `~/Library/Developer/SimRun/data` (follows `SIMRUN_DATA`) for default profiles, and `Library/SimRun/Shared/<iOS|watchOS>`
    in the container of any other. Format in `include/keychain.h`: per item its class, a UUID, the app that added it, the `kSecAttr*` attributes
    under their own keys (`acct`, `svce`, `agrp`, `cdat`, …) and the value — a password as a `<string>` when it is
    UTF-8, anything else as `<data>`. Every call locks the file (`flock` on `….lock`), reads it, and replaces it
    atomically if it changed it. No cache, so hand edits and deletions in the tab Data apply at once.
  - Matching: every attribute in the query must match (a missing string/data attribute equals the empty one);
    `kSecMatchLimit` (one / all / n), `kSecReturnData` / `Attributes` / `Ref` / `PersistentRef` in any combination
    (one → the object itself, several → a dictionary; with a limit > 1 → an array), `kSecValuePersistentRef`,
    `kSecValueRef` and `kSecMatchItemList` name items. Unset `kSecAttrSynchronizable` matches only non-syncing items,
    as on iOS; `kSecAttrSynchronizableAny` matches both.
  - Uniqueness per class, on add and on update (`errSecDuplicateItem`): passwords by account + service (internet:
    account, security domain, server, protocol, auth type, port, path), certificates by type + issuer + serial,
    keys by class + application label + tag + type + size, all within an access group and sync state.
  - Access groups: from the app's entitlements — the `__TEXT,__entitlements` section Xcode gives simulator builds, or
    the code signature's entitlements blob — `keychain-access-groups`, then `application-identifier`, then app groups;
    then the bundle id, the only one of a device build, whose converted copy is signed ad hoc, without entitlements. Adds without `kSecAttrAccessGroup` go to the first; queries without one see all of
    the app's groups (so apps don't see each other's items). Any group may be named explicitly: no entitlement check.
  - Ignored: `kSecAttrAccessControl` (no biometry or passcode prompt; the item is just stored), `kSecUse*`
    (authentication context, prompts, data-protection keychain), token ids. `kSecAttrAccessible` is stored and
    matched but means nothing — the "device" is always unlocked.
- **Keys and certificates** are stored as their external representation (`SecKeyCopyExternalRepresentation`,
  `SecCertificateCopyData`) plus the attributes securityd would record (`SecKeyCopyAttributes`; for certificates the
  subject summary as label, normalized subject/issuer, serial, public key hash). `kSecReturnRef` recreates a
  `SecKey` / `SecCertificate` from them, so a key found later signs and decrypts like the original. An **identity** is
  a stored certificate plus the private key whose application label is its public key hash (`SecIdentityCreate`);
  adding one stores both halves, deleting one removes both.
- **Permanent keys**: `SecKeyCreateRandomKey` with `kSecAttrIsPermanent` (top level, or in `kSecPrivateKeyAttrs` /
  `kSecPublicKeyAttrs`) adds the key from inside Security.framework, a call within one image that interposing can't
  catch. So it is interposed as well: the key is generated without permanence and then added here with the attributes
  meant for each half. `SecKeyGeneratePair` goes the same way.
- **The tab Data** (`src/host/simrund/inspector/data.m`) lists the items that the run's app and its extensions have added, in the profile of the
  run. Passwords stay hidden until **Show Password**, and hide again when the tab goes. **Copy Password** marks the copy as concealed, so
  clipboard managers that honor it keep none. **Delete Item…** asks first. The default profile's file is shared, so apps with a common access
  group lose the item too. A damaged file is told as such.

`KEYCHAIN_DISABLE=1` leaves the SecItem API alone (calls go to securityd, i.e. fail with -34018 as before).

## Not supported

- Access control: no Face ID / passcode prompts, `LAContext` is never consulted; items are always readable.
- Keys whose data can't be exported can't be stored (`errSecParam`); that includes Secure Enclave keys
  (`kSecAttrTokenIDSecureEnclave`, untested).
- Only calls that cross into Security.framework are seen: other Security.framework internals that store items
  themselves bypass the store.
- iCloud Keychain sync: `kSecAttrSynchronizable` is an attribute like any other.
- Shared web credentials (`SecAddSharedWebCredential`), Password AutoFill, `ASAuthorizationPasswordProvider`.
