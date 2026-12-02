# Workflows that run on an event

<!-- Draft for docs.zestssh.com (5.0, step 5.5). The editor's labels for choosing events are not built
yet; this page says what the app does once they are. Demo data only. -->

A workflow can run by itself when something happens on the device that saw it, as well as on a schedule:

- a host connected;
- a session closed;
- a command or a script failed;
- a scheduled task failed;
- a backup or a sync failed;
- a server monitor alert fired.

For an event of a host (the first four but the scheduled task, and an alert), you can choose which hosts
or groups it watches; by default, all your own (Personal) hosts. Team hosts never start a workflow.

## With nobody there

A workflow an event starts runs with nobody there, exactly as a schedule runs one: only on hosts whose key
has "Allow unattended runs" on, and a Script step only as its approved plan says.

## What the run is told

The run can use what the event was, by its name, in a step's command or a Notify step's message:

| Token | What it is |
|---|---|
| `{{event.kind}}` | The event: `host_connected`, `session_closed`, `command_failed`, `scheduled_task_failed`, `backup_or_sync_failed` or `monitor_alert` |
| `{{event.host_id}}` | The host's id, where the event is of a host |
| `{{event.session_id}}` | The session's id, for a host connected or a session closed |
| `{{event.exit_code}}` | The exit code, for a command or a scheduled task that failed |

Nothing else is passed: never a password, a key, or what a terminal printed.

## Loops and limits

- A run an event started never starts another: what it does fires no event that starts a workflow, and
  while it runs, no event starts one.
- Each trigger starts at most 6 runs in an hour. Past that it is turned off, and a notice says so; turn
  it on again in the workflow.
