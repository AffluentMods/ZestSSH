import 'package:zest_ssh_core/dartssh2.dart' show SSHHostCertificateProblem;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/desktop_providers.dart' show HostCertificateNoticeEvent;
import 'package:zestssh/utils/host_address.dart';

/// Why a host certificate did not count ([problem]), in the person's
/// language; [name] is the name the host was reached by.
String hostCertificateWhy(AppLocalizations l10n, SSHHostCertificateProblem problem, String name) =>
    switch (problem) {
      SSHHostCertificateProblem.removedAuthority => l10n.hostCertWhyRemovedAuthority,
      SSHHostCertificateProblem.unknownAuthority => l10n.hostCertWhyUnknownAuthority,
      SSHHostCertificateProblem.unsupportedAuthority => l10n.hostCertWhyUnsupportedAuthority,
      SSHHostCertificateProblem.badSignature => l10n.hostCertWhyBadSignature,
      SSHHostCertificateProblem.weakSignature => l10n.hostCertWhyWeakSignature,
      SSHHostCertificateProblem.notHostCertificate => l10n.hostCertWhyNotHost,
      SSHHostCertificateProblem.notYetValid => l10n.hostCertWhyNotYetValid,
      SSHHostCertificateProblem.expired => l10n.hostCertWhyExpired,
      SSHHostCertificateProblem.noPrincipals => l10n.hostCertWhyNoPrincipals,
      SSHHostCertificateProblem.wrongPrincipal => l10n.hostCertWhyWrongPrincipal(name),
      SSHHostCertificateProblem.criticalOption => l10n.hostCertWhyCriticalOption,
    };

/// What the person is told of a host certificate that did not count: the
/// host and why, the address masked in recording mode.
String hostCertificateNoticeText(AppLocalizations l10n, HostCertificateNoticeEvent event) {
  final target = Redactable.address(hostWithPort(event.host, event.port)).display;
  return l10n.hostCertNotAccepted(
      target, hostCertificateWhy(l10n, event.problem, Redactable.address(event.host).display));
}
