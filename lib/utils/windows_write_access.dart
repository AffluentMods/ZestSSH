// Who may change a file or a folder on Windows, read through dart:ffi (no
// code in the runner, no program started). Asked before a program found in a
// folder is run for the person: a folder any account of the PC may write to
// (one made under ProgramData by whoever came first, a folder at the root of
// a drive) holds whatever the last of them put there.
//
// GetNamedSecurityInfoW (advapi32) gives the owner and the list of rights
// (the DACL); GetAclInformation and GetAce walk the list;
// ConvertSidToStringSidW names who a rule is for; OpenProcessToken and
// GetTokenInformation give the account this app runs as;
// NetLocalGroupGetMembers (netapi32) the accounts that are administrators of
// this PC (the group's name, which differs with Windows' language, comes
// from its SID through LookupAccountSidW). Every call only reads. Anything
// that fails or has a shape not known here answers "others may write": what
// cannot be checked is not run from.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _GetNamedSecurityInfoC = Uint32 Function(Pointer<Utf16>, Int32, Uint32, Pointer<Pointer<Void>>,
    Pointer<Pointer<Void>>, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>);
typedef _GetNamedSecurityInfoDart = int Function(Pointer<Utf16>, int, int, Pointer<Pointer<Void>>,
    Pointer<Pointer<Void>>, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>, Pointer<Pointer<Void>>);
typedef _GetAclInformationC = Int32 Function(Pointer<Void>, Pointer<Uint32>, Uint32, Int32);
typedef _GetAclInformationDart = int Function(Pointer<Void>, Pointer<Uint32>, int, int);
typedef _GetAceC = Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Uint8>>);
typedef _GetAceDart = int Function(Pointer<Void>, int, Pointer<Pointer<Uint8>>);
typedef _ConvertSidC = Int32 Function(Pointer<Void>, Pointer<Pointer<Utf16>>);
typedef _ConvertSidDart = int Function(Pointer<Void>, Pointer<Pointer<Utf16>>);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void>);
typedef _GetCurrentProcessC = IntPtr Function();
typedef _GetCurrentProcessDart = int Function();
typedef _OpenProcessTokenC = Int32 Function(IntPtr, Uint32, Pointer<IntPtr>);
typedef _OpenProcessTokenDart = int Function(int, int, Pointer<IntPtr>);
typedef _GetTokenInformationC = Int32 Function(IntPtr, Int32, Pointer<Uint8>, Uint32, Pointer<Uint32>);
typedef _GetTokenInformationDart = int Function(int, int, Pointer<Uint8>, int, Pointer<Uint32>);
typedef _CloseHandleC = Int32 Function(IntPtr);
typedef _CloseHandleDart = int Function(int);
typedef _StringToSidC = Int32 Function(Pointer<Utf16>, Pointer<Pointer<Void>>);
typedef _StringToSidDart = int Function(Pointer<Utf16>, Pointer<Pointer<Void>>);
typedef _LookupAccountSidC = Int32 Function(Pointer<Utf16>, Pointer<Void>, Pointer<Utf16>, Pointer<Uint32>,
    Pointer<Utf16>, Pointer<Uint32>, Pointer<Uint32>);
typedef _LookupAccountSidDart = int Function(Pointer<Utf16>, Pointer<Void>, Pointer<Utf16>, Pointer<Uint32>,
    Pointer<Utf16>, Pointer<Uint32>, Pointer<Uint32>);
typedef _GroupMembersC = Uint32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32, Pointer<Pointer<Pointer<Void>>>,
    Uint32, Pointer<Uint32>, Pointer<Uint32>, Pointer<IntPtr>);
typedef _GroupMembersDart = int Function(Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Pointer<Pointer<Void>>>, int,
    Pointer<Uint32>, Pointer<Uint32>, Pointer<IntPtr>);
typedef _NetFreeC = Uint32 Function(Pointer<Void>);
typedef _NetFreeDart = int Function(Pointer<Void>);

/// SE_FILE_OBJECT.
const _kFileObject = 1;

/// OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION.
const _kOwnerAndDacl = 0x1 | 0x4;

/// ACL_INFORMATION_CLASS.AclSizeInformation, whose answer is three DWORDs:
/// the count of rules first.
const _kAclSizeInformation = 2;

/// ACCESS_ALLOWED_ACE_TYPE, ACCESS_DENIED_ACE_TYPE and
/// ACCESS_ALLOWED_CALLBACK_ACE_TYPE: a header of four bytes (type, flags,
/// size), the rights, then who.
const _kAllow = 0;
const _kDeny = 1;
const _kAllowCallback = 9;

/// INHERIT_ONLY_ACE: a rule for what is made inside, not for the thing.
const _kInheritOnly = 0x08;

/// TOKEN_QUERY, and TOKEN_INFORMATION_CLASS.TokenUser.
const _kTokenQuery = 0x8;
const _kTokenUser = 1;

/// The rights that change a file or a folder: write or add to it (in a
/// folder: make a file or a folder), its extended attributes and attributes,
/// delete what is inside, delete it, change its rights, take it over, and the
/// generic write and all an inherited rule may carry.
const kWindowsWriteRights = 0x2 | 0x4 | 0x10 | 0x40 | 0x100 | 0x10000 | 0x40000 | 0x80000 | 0x10000000 | 0x40000000;

/// Who may always change things: Administrators, SYSTEM, TrustedInstaller
/// (Windows' own installer), and CREATOR OWNER (a stand-in for whoever makes
/// something, which is then one of the others or the person).
const kWindowsTrustedWriters = {
  'S-1-5-32-544',
  'S-1-5-18',
  'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464',
  'S-1-3-0',
};

/// The local Administrators group.
const _kAdministrators = 'S-1-5-32-544';

/// Whether [sid] is an app package's or an app capability's (S-1-15-2-...,
/// S-1-15-3-...). A rule for one adds a condition for a sandboxed app, which
/// still needs the rights of the account it runs as: by itself it lets no
/// other account in.
bool _appContainerSid(String sid) => sid.startsWith('S-1-15-2-') || sid.startsWith('S-1-15-3-');

/// One rule of a list of rights, as [othersMayWrite] reads it.
class WindowsAccessRule {
  const WindowsAccessRule({required this.sid, required this.rights, required this.allows, this.inheritOnly = false});

  final String sid;
  final int rights;

  /// An allow rule; false for a deny rule.
  final bool allows;
  final bool inheritOnly;
}

/// Whether anyone but [trusted], [administrators] (the accounts that are
/// administrators of the PC, who may change anything on it as it is) and [me]
/// (the account the app runs as) may change the thing whose owner is [owner]
/// and whose rules are [rules]. Its owner may always change its rights, so an
/// owner that is someone else counts. Pure, for tests.
bool othersMayWrite({
  required String owner,
  required List<WindowsAccessRule> rules,
  required String? me,
  Set<String> administrators = const {},
  Set<String> trusted = kWindowsTrustedWriters,
}) {
  bool known(String sid) => trusted.contains(sid) || administrators.contains(sid) || (me != null && sid == me);
  if (!known(owner)) return true;
  for (final rule in rules) {
    if (!rule.allows || rule.inheritOnly || _appContainerSid(rule.sid)) continue;
    if ((rule.rights & kWindowsWriteRights) != 0 && !known(rule.sid)) return true;
  }
  return false;
}

/// Reads Windows' word on who may change a file or folder.
class WindowsWriteAccess {
  WindowsWriteAccess._();

  static final WindowsWriteAccess instance = WindowsWriteAccess._();

  _GetNamedSecurityInfoDart? _getInfo;
  _GetAclInformationDart? _getAclInformation;
  _GetAceDart? _getAce;
  _ConvertSidDart? _convertSid;
  _LocalFreeDart? _localFree;
  String? _me;
  bool _meRead = false;
  Set<String>? _administrators;

  void _load() {
    if (_getInfo != null) return;
    final advapi = DynamicLibrary.open('advapi32.dll');
    final kernel = DynamicLibrary.open('kernel32.dll');
    _getAclInformation = advapi.lookupFunction<_GetAclInformationC, _GetAclInformationDart>('GetAclInformation');
    _getAce = advapi.lookupFunction<_GetAceC, _GetAceDart>('GetAce');
    _convertSid = advapi.lookupFunction<_ConvertSidC, _ConvertSidDart>('ConvertSidToStringSidW');
    _localFree = kernel.lookupFunction<_LocalFreeC, _LocalFreeDart>('LocalFree');
    _getInfo = advapi.lookupFunction<_GetNamedSecurityInfoC, _GetNamedSecurityInfoDart>('GetNamedSecurityInfoW');
  }

  String? _sidText(Pointer<Void> sid) {
    final out = calloc<Pointer<Utf16>>();
    try {
      if (_convertSid!(sid, out) == 0 || out.value == nullptr) return null;
      final text = out.value.toDartString();
      _localFree!(out.value.cast());
      return text;
    } finally {
      calloc.free(out);
    }
  }

  /// The account this app runs as, as a SID; null where it cannot be read.
  String? get me {
    if (_meRead) return _me;
    _meRead = true;
    final token = calloc<IntPtr>();
    final needed = calloc<Uint32>();
    Pointer<Uint8>? buffer;
    try {
      _load();
      final advapi = DynamicLibrary.open('advapi32.dll');
      final kernel = DynamicLibrary.open('kernel32.dll');
      final current = kernel.lookupFunction<_GetCurrentProcessC, _GetCurrentProcessDart>('GetCurrentProcess');
      final open = advapi.lookupFunction<_OpenProcessTokenC, _OpenProcessTokenDart>('OpenProcessToken');
      final info = advapi.lookupFunction<_GetTokenInformationC, _GetTokenInformationDart>('GetTokenInformation');
      final close = kernel.lookupFunction<_CloseHandleC, _CloseHandleDart>('CloseHandle');
      if (open(current(), _kTokenQuery, token) == 0) return null;
      try {
        info(token.value, _kTokenUser, nullptr, 0, needed);
        if (needed.value == 0 || needed.value > 4096) return null;
        buffer = calloc<Uint8>(needed.value);
        if (info(token.value, _kTokenUser, buffer, needed.value, needed) == 0) return null;
        // TOKEN_USER begins with the pointer to the account's SID.
        final sid = buffer.cast<Pointer<Void>>().value;
        _me = _sidText(sid);
      } finally {
        close(token.value);
      }
    } catch (_) {
      _me = null;
    } finally {
      calloc.free(token);
      calloc.free(needed);
      if (buffer != null) calloc.free(buffer);
    }
    return _me;
  }

  /// The accounts (and groups) that are members of this PC's Administrators
  /// group, as SIDs; none where they cannot be read.
  Set<String> get administrators => _administrators ??= _readAdministrators();

  Set<String> _readAdministrators() {
    final out = <String>{};
    final text = _kAdministrators.toNativeUtf16();
    final sid = calloc<Pointer<Void>>();
    final name = calloc<Uint16>(260).cast<Utf16>();
    final domain = calloc<Uint16>(260).cast<Utf16>();
    final nameLength = calloc<Uint32>()..value = 260;
    final domainLength = calloc<Uint32>()..value = 260;
    final use = calloc<Uint32>();
    final members = calloc<Pointer<Pointer<Void>>>();
    final read = calloc<Uint32>();
    final total = calloc<Uint32>();
    try {
      _load();
      final advapi = DynamicLibrary.open('advapi32.dll');
      final netapi = DynamicLibrary.open('netapi32.dll');
      final toSid = advapi.lookupFunction<_StringToSidC, _StringToSidDart>('ConvertStringSidToSidW');
      final lookup = advapi.lookupFunction<_LookupAccountSidC, _LookupAccountSidDart>('LookupAccountSidW');
      final groupMembers = netapi.lookupFunction<_GroupMembersC, _GroupMembersDart>('NetLocalGroupGetMembers');
      final netFree = netapi.lookupFunction<_NetFreeC, _NetFreeDart>('NetApiBufferFree');
      if (toSid(text, sid) == 0 || sid.value == nullptr) return out;
      try {
        if (lookup(nullptr, sid.value, name, nameLength, domain, domainLength, use) == 0) return out;
      } finally {
        _localFree!(sid.value);
      }
      // Level 0: each member is the pointer to its SID. All of them in one answer.
      if (groupMembers(nullptr, name, 0, members, 0xFFFFFFFF, read, total, nullptr) != 0) return out;
      if (members.value == nullptr) return out;
      try {
        for (var i = 0; i < read.value && i < 4096; i++) {
          final member = _sidText(members.value[i]);
          if (member != null) out.add(member);
        }
      } finally {
        netFree(members.value.cast());
      }
    } catch (_) {
      // Not read: only the group itself counts.
    } finally {
      calloc.free(text);
      calloc.free(sid);
      calloc.free(name);
      calloc.free(domain);
      calloc.free(nameLength);
      calloc.free(domainLength);
      calloc.free(use);
      calloc.free(members);
      calloc.free(read);
      calloc.free(total);
    }
    return out;
  }

  /// Whether an account other than the PC's administrators, SYSTEM, Windows'
  /// own installer and the one this app runs as may change the file or
  /// folder at [path]. True as well where that cannot be read.
  bool othersMayChange(String path) {
    if (!Platform.isWindows) return false;
    final name = path.toNativeUtf16();
    final owner = calloc<Pointer<Void>>();
    final dacl = calloc<Pointer<Void>>();
    final descriptor = calloc<Pointer<Void>>();
    final size = calloc<Uint32>(3);
    final ace = calloc<Pointer<Uint8>>();
    try {
      _load();
      if (_getInfo!(name, _kFileObject, _kOwnerAndDacl, owner, nullptr, dacl, nullptr, descriptor) != 0) return true;
      // No list at all: everyone may do everything.
      if (owner.value == nullptr || dacl.value == nullptr) return true;
      final ownerSid = _sidText(owner.value);
      if (ownerSid == null) return true;
      if (_getAclInformation!(dacl.value, size, 12, _kAclSizeInformation) == 0) return true;
      final rules = <WindowsAccessRule>[];
      for (var i = 0; i < size[0]; i++) {
        if (_getAce!(dacl.value, i, ace) == 0 || ace.value == nullptr) return true;
        final type = ace.value[0];
        final flags = ace.value[1];
        if (type != _kAllow && type != _kDeny && type != _kAllowCallback) return true;
        final rights = ace.value.cast<Uint32>()[1];
        final sid = _sidText((ace.value + 8).cast());
        if (sid == null) return true;
        rules.add(WindowsAccessRule(
            sid: sid, rights: rights, allows: type != _kDeny, inheritOnly: (flags & _kInheritOnly) != 0));
      }
      return othersMayWrite(owner: ownerSid, rules: rules, me: me, administrators: administrators);
    } catch (_) {
      return true;
    } finally {
      if (descriptor.value != nullptr) _localFree?.call(descriptor.value);
      calloc.free(name);
      calloc.free(owner);
      calloc.free(dacl);
      calloc.free(descriptor);
      calloc.free(size);
      calloc.free(ace);
    }
  }
}

/// Whether the program at [path] on Windows is one only the person and the
/// PC's administrators could have put there: neither the file nor the folder
/// it is in may be changed by another account. Elsewhere, true.
bool windowsProgramPlaceTrusted(String path) {
  if (!Platform.isWindows) return true;
  final slash = path.lastIndexOf(r'\');
  if (slash <= 0) return false;
  final access = WindowsWriteAccess.instance;
  // (A drive's own folder keeps its backslash: `C:\`.)
  final folder = slash == 2 ? path.substring(0, 3) : path.substring(0, slash);
  return !access.othersMayChange(folder) && !access.othersMayChange(path);
}
