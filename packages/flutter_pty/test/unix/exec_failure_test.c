// Checks what flutter_pty does on Linux, macOS and Android when the program
// it is to start cannot be started (src/flutter_pty_unix.c, src/forkpty.c):
// the child process that was made for it ends there, with status 127 and the
// reason written to the terminal, and never comes back out of pty_create.
//
// The child is a copy of the whole app. Where it came back, it went on as a
// second app: it held every file and socket the app had open, read from one
// of them on a thread of its own, and ran the app's code.
//
// Not part of the plugin's build. On Linux or macOS, in this folder:
//
//   cc -Wall -pthread -o /tmp/exec_failure_test exec_failure_test.c && /tmp/exec_failure_test
//
// It prints each case and ends with "all passed", or says which failed.

#include "../../src/flutter_pty.c"

#include <string.h>
#include <sys/stat.h>
#include <time.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

// What the plugin posted to the exit port, and to the output port.
static int have_status = 0;
static int64_t status = 0;
static char output[8192];
static size_t output_length = 0;

static bool post_integer(Dart_Port port, int64_t message)
{
    (void)port;
    pthread_mutex_lock(&lock);
    status = message;
    have_status = 1;
    pthread_mutex_unlock(&lock);
    return true;
}

static bool post_object(Dart_Port port, Dart_CObject *message)
{
    (void)port;
    pthread_mutex_lock(&lock);
    size_t n = (size_t)message->value.as_typed_data.length;
    if (output_length + n < sizeof(output))
    {
        memcpy(output + output_length, message->value.as_typed_data.values, n);
        output_length += n;
        output[output_length] = 0;
    }
    pthread_mutex_unlock(&lock);
    return true;
}

static int failures = 0;

// Starts [program] with [arguments] (the program first) and holds what comes
// of it against [expected_status] and, where given, [expected_words] in what
// it wrote to the terminal.
static void check(const char *name, char *program, char **arguments, int expected_status, const char *expected_words)
{
    pid_t me = getpid();

    pthread_mutex_lock(&lock);
    have_status = 0;
    output_length = 0;
    output[0] = 0;
    pthread_mutex_unlock(&lock);

    PtyOptions options;
    memset(&options, 0, sizeof(options));
    options.rows = 24;
    options.cols = 80;
    options.executable = program;
    options.arguments = arguments;
    options.stdout_port = 1;
    options.exit_port = 2;

    PtyHandle *handle = pty_create(&options);

    if (getpid() != me)
    {
        // The child, back out of pty_create: the fault. It says so with a
        // status of its own and ends without running anything more.
        _exit(42);
    }

    if (handle == NULL)
    {
        printf("FAIL %s: no terminal was made\n", name);
        failures++;
        return;
    }

    // Up to five seconds for the status, then a moment for the last words.
    int got = 0;
    for (int i = 0; i < 500 && !got; i++)
    {
        struct timespec pause = {0, 10 * 1000 * 1000};
        nanosleep(&pause, NULL);
        pthread_mutex_lock(&lock);
        got = have_status;
        pthread_mutex_unlock(&lock);
    }
    struct timespec pause = {0, 100 * 1000 * 1000};
    nanosleep(&pause, NULL);

    pthread_mutex_lock(&lock);
    if (!got)
    {
        printf("FAIL %s: no exit status came\n", name);
        failures++;
    }
    else if (status == 42)
    {
        printf("FAIL %s: the child process came back out of pty_create\n", name);
        failures++;
    }
    else if (status != expected_status)
    {
        printf("FAIL %s: exit status %lld, expected %d\n", name, (long long)status, expected_status);
        failures++;
    }
    else if (expected_words != NULL && strstr(output, expected_words) == NULL)
    {
        printf("FAIL %s: the terminal was not told \"%s\"; it got \"%s\"\n", name, expected_words, output);
        failures++;
    }
    else
    {
        printf("ok   %s (status %lld)\n", name, (long long)status);
    }
    pthread_mutex_unlock(&lock);
}

int main(void)
{
    // The two calls of the Dart API the plugin makes, taken by this test.
    Dart_PostInteger_DL = post_integer;
    Dart_PostCObject_DL = post_object;

    // A program that runs: its own status comes back.
    char *runs[] = {"/bin/sh", "-c", "echo started; exit 7", NULL};
    check("a program that runs ends with its own status", "/bin/sh", runs, 7, "started");

    // A file that is there and may not be run.
    char script[] = "/tmp/flutter_pty_test_XXXXXX";
    int fd = mkstemp(script);
    if (fd < 0)
    {
        perror("mkstemp");
        return 2;
    }
    const char *text = "#!/bin/sh\necho ran\n";
    if (write(fd, text, strlen(text)) < 0)
    {
        perror("write");
        return 2;
    }
    fchmod(fd, 0644);
    close(fd);
    char *not_a_program[] = {script, NULL};
    check("a file that may not be run", script, not_a_program, 127, "Permission denied");
    unlink(script);

    // A program that is not there.
    char *gone[] = {"/nonexistent/flutter-pty-test-shell", NULL};
    check("a program that is not there", "/nonexistent/flutter-pty-test-shell", gone, 127, "No such file");

    if (failures == 0)
    {
        printf("all passed\n");
        return 0;
    }
    printf("%d failed\n", failures);
    return 1;
}
