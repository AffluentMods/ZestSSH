// Checks what flutter_pty gives CreateProcessW on Windows
// (src/flutter_pty_win_command.h): each argument comes back whole and as it
// was when the command line is read the way Windows programs read it
// (CommandLineToArgvW), the program is not given its own path again, a path
// with spaces stays one, and UTF-8 is converted, not widened byte by byte.
//
// Not part of the plugin's build. From a Developer Command Prompt for Visual
// Studio, in this folder:
//
//   cl /nologo /W4 /utf-8 command_line_test.c shell32.lib && command_line_test.exe
//
// It prints each case and ends with "all passed", or says which failed.

#include <stdio.h>
#include <Windows.h>
#include <shellapi.h>

#include "../../src/flutter_pty_win_command.h"

static int failures = 0;

// Builds the command line for [program] and [arguments] (count of them,
// without the program) as the Dart side passes them (the program first
// again), reads it back with CommandLineToArgvW and compares.
static void check(const char *name, const char *program, const char **arguments, int count)
{
    char *argv[32];
    argv[0] = (char *)program;
    for (int i = 0; i < count; i++)
    {
        argv[i + 1] = (char *)arguments[i];
    }
    argv[count + 1] = NULL;

    LPWSTR command = build_command(program, argv);
    if (command == NULL)
    {
        printf("FAIL %s: no command line\n", name);
        failures++;
        return;
    }

    int read = 0;
    LPWSTR *back = CommandLineToArgvW(command, &read);
    int ok = back != NULL && read == count + 1;

    LPWSTR want = utf8_to_wide(program);
    ok = ok && wcscmp(back[0], want) == 0;
    free(want);

    for (int i = 0; ok && i < count; i++)
    {
        want = utf8_to_wide(arguments[i]);
        ok = wcscmp(back[i + 1], want) == 0;
        free(want);
    }

    printf("%s %s: %ls\n", ok ? "ok  " : "FAIL", name, command);
    if (!ok)
    {
        failures++;
        for (int i = 0; back != NULL && i < read; i++)
        {
            printf("     read [%d] %ls\n", i, back[i]);
        }
    }

    LocalFree(back);
    free(command);
}

int main(void)
{
    SetConsoleOutputCP(CP_UTF8);

    const char *none[] = {0};
    check("no arguments", "C:\\Windows\\System32\\cmd.exe", none, 0);

    const char *plain[] = {"-NoLogo", "-NoProfile"};
    check("plain arguments", "C:\\Program Files\\PowerShell\\7\\pwsh.exe", plain, 2);

    const char *spaces[] = {"a b", "  ", "two words here"};
    check("a program path and arguments with spaces", "D:\\My Tools\\x.exe", spaces, 3);

    const char *empty[] = {"", "x", ""};
    check("empty arguments", "C:\\t.exe", empty, 3);

    const char *quotes[] = {"say \"hi\"", "\"", "a\\\"b", "x\"y z"};
    check("double quotes", "C:\\t.exe", quotes, 4);

    const char *backslashes[] = {"C:\\dir\\", "C:\\dir with space\\", "\\\\server\\share", "a\\\\\"b", "\\"};
    check("backslashes, before a quote and at the end", "C:\\t.exe", backslashes, 5);

    const char *shell[] = {"/c", "echo", "a & calc", "x|y", "%PATH%", "^"};
    check("characters cmd would act on stay in their argument", "C:\\t.exe", shell, 6);

    const char *tabs[] = {"a\tb", "line\nbreak", "v\vt"};
    check("tabs and line breaks", "C:\\t.exe", tabs, 3);

    const char *unicode[] = {"caf\xC3\xA9", "\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E", "\xF0\x9F\x98\x80 smile"};
    check("UTF-8", "C:\\Users\\Jos\xC3\xA9\\bin\\t.exe", unicode, 3);

    // A program path cannot hold a double quote: refused, never guessed at.
    if (build_command("C:\\a\"b.exe", (char *[]){"C:\\a\"b.exe", NULL}) != NULL)
    {
        printf("FAIL a program path with a quote was not refused\n");
        failures++;
    }

    // The environment: each entry converted, each ended by a NUL, one more at
    // the end.
    char *environment[] = {"A=1", "NAME=Jos\xC3\xA9", NULL};
    LPWSTR block = build_environment(environment);
    const WCHAR expected[] = L"A=1\0NAME=Jos\u00e9\0";
    if (block == NULL || memcmp(block, expected, sizeof(expected)) != 0)
    {
        printf("FAIL the environment block\n");
        failures++;
    }
    else
    {
        printf("ok   the environment block\n");
    }
    free(block);

    LPWSTR folder = build_working_directory("C:\\Users\\Jos\xC3\xA9");
    if (folder == NULL || wcscmp(folder, L"C:\\Users\\Jos\u00e9") != 0)
    {
        printf("FAIL the working directory\n");
        failures++;
    }
    else
    {
        printf("ok   the working directory\n");
    }
    free(folder);

    if (failures != 0)
    {
        printf("%d failed\n", failures);
        return 1;
    }
    printf("all passed\n");
    return 0;
}
