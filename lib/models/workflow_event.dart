import 'package:zestssh/models/workflow.dart';

/// What an event tells the run it starts (5.0, step 5.5): named data only, never a secret or what a
/// terminal printed.
class WorkflowEventData {
  const WorkflowEventData(this.event, {this.hostId, this.sessionId, this.exitCode});

  final WorkflowEvent event;
  final String? hostId;
  final String? sessionId;
  final int? exitCode;

  /// The tokens a step's text may hold, each an id or a number (anything else is left empty).
  Map<String, String> get tokens => {
        '{{event.kind}}': event.key,
        '{{event.host_id}}': _plain(hostId),
        '{{event.session_id}}': _plain(sessionId),
        '{{event.exit_code}}': exitCode?.toString() ?? '',
      };

  static String _plain(String? v) => v != null && RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(v) ? v : '';
}

/// Where events go: the app's hub once it is up (workflow_events.dart). What fires one calls [fire] and
/// needs nothing else of the app; nothing happens while no hub is attached.
abstract final class WorkflowEvents {
  static void Function(WorkflowEventData data)? _sink;

  static void fire(WorkflowEventData data) => _sink?.call(data);

  static void attach(void Function(WorkflowEventData data) sink) => _sink = sink;

  static void detach(void Function(WorkflowEventData data) sink) {
    if (identical(_sink, sink)) _sink = null;
  }
}
