// What CreateProcessW is given on Windows: the command line, the environment
// block and the working directory, from the UTF-8 strings the Dart side
// passes. Kept apart from flutter_pty_win.c, with nothing of Dart's in it, so
// that test/windows/command_line_test.c can check it on its own.
//
// Changed from flutter_pty 0.4.2, which joined the program and its arguments
// with a space and no quoting (an argument with a space or a quote in it came
// apart or ran together, and a program under C:\Program Files was looked for
// as C:\Program.exe), put the program's own path in again as its first
// argument (the Dart side puts the program first in the arguments, as execvp
// on the other systems wants), and widened each byte to a wide character, so
// that anything but ASCII came out garbled.

#ifndef FLUTTER_PTY_WIN_COMMAND_H_
#define FLUTTER_PTY_WIN_COMMAND_H_

#include <stdlib.h>
#include <string.h>
#include <Windows.h>

// [text], UTF-8, as a wide string of its own, or NULL where it does not
// convert or there is no memory for it.
static LPWSTR utf8_to_wide(const char *text)
{
    int length = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);

    if (length <= 0)
    {
        return NULL;
    }

    LPWSTR wide = malloc(length * sizeof(WCHAR));

    if (wide == NULL)
    {
        return NULL;
    }

    if (MultiByteToWideChar(CP_UTF8, 0, text, -1, wide, length) <= 0)
    {
        free(wide);
        return NULL;
    }

    return wide;
}

// Writes [count] copies of [c] at [out] + [*at].
static void put_chars(char *out, size_t *at, char c, size_t count)
{
    for (size_t i = 0; i < count; i++)
    {
        out[(*at)++] = c;
    }
}

// Writes [argument] at [out] + [*at] so that CommandLineToArgvW and the C
// runtime's own parsing read it back as one argument, as it is: left as it
// is where nothing in it would be read otherwise, else in double quotes, with
// a backslash before each double quote in it and the backslashes that come
// right before a double quote (or before the closing one) doubled. The rules
// are those of "Parsing C command-line arguments" in Microsoft's C runtime
// documentation. At most 2 * strlen(argument) + 2 bytes are written.
static void put_argument(char *out, size_t *at, const char *argument)
{
    if (argument[0] != 0 && strpbrk(argument, " \t\n\v\"") == NULL)
    {
        size_t length = strlen(argument);
        memcpy(out + *at, argument, length);
        *at += length;
        return;
    }

    out[(*at)++] = '"';

    for (const char *p = argument;; p++)
    {
        size_t backslashes = 0;

        while (*p == '\\')
        {
            p++;
            backslashes++;
        }

        if (*p == 0)
        {
            // Before the closing quote, each backslash is doubled so that
            // none of them escapes it.
            put_chars(out, at, '\\', backslashes * 2);
            break;
        }

        if (*p == '"')
        {
            put_chars(out, at, '\\', backslashes * 2 + 1);
            out[(*at)++] = '"';
        }
        else
        {
            put_chars(out, at, '\\', backslashes);
            out[(*at)++] = *p;
        }
    }

    out[(*at)++] = '"';
}

// The command line for [executable] and [arguments] (NULL-terminated; its
// first entry is the program again, as execvp takes it, and is left out
// here), as a wide string of its own, or NULL. The program is put first in
// double quotes, so that CreateProcessW takes the whole path whatever spaces
// it has; a path cannot hold a double quote, and one that does is refused
// (NULL). Each argument after it is quoted as [put_argument] says.
static LPWSTR build_command(const char *executable, char **arguments)
{
    if (executable == NULL || strchr(executable, '"') != NULL)
    {
        return NULL;
    }

    size_t size = strlen(executable) + 3;

    if (arguments != NULL && arguments[0] != NULL)
    {
        for (int i = 1; arguments[i] != NULL; i++)
        {
            size += 1 + 2 * strlen(arguments[i]) + 2;
        }
    }

    char *line = malloc(size);

    if (line == NULL)
    {
        return NULL;
    }

    size_t at = 0;

    line[at++] = '"';
    memcpy(line + at, executable, strlen(executable));
    at += strlen(executable);
    line[at++] = '"';

    if (arguments != NULL && arguments[0] != NULL)
    {
        for (int i = 1; arguments[i] != NULL; i++)
        {
            line[at++] = ' ';
            put_argument(line, &at, arguments[i]);
        }
    }

    line[at] = 0;

    LPWSTR command = utf8_to_wide(line);

    free(line);

    return command;
}

// The environment block for [environment] ("NAME=value" strings, UTF-8,
// NULL-terminated): each as a wide string ended by a NUL, and one NUL more
// at the end. NULL where one does not convert or there is no memory.
static LPWSTR build_environment(char **environment)
{
    size_t length = 1;

    if (environment != NULL)
    {
        for (int i = 0; environment[i] != NULL; i++)
        {
            int one = MultiByteToWideChar(CP_UTF8, 0, environment[i], -1, NULL, 0);

            if (one <= 0)
            {
                return NULL;
            }

            length += one;
        }
    }

    LPWSTR block = malloc(length * sizeof(WCHAR));

    if (block == NULL)
    {
        return NULL;
    }

    size_t at = 0;

    if (environment != NULL)
    {
        for (int i = 0; environment[i] != NULL; i++)
        {
            int one = MultiByteToWideChar(CP_UTF8, 0, environment[i], -1, block + at, (int)(length - at));

            if (one <= 0)
            {
                free(block);
                return NULL;
            }

            at += one;
        }
    }

    block[at] = 0;

    return block;
}

// [working_directory] as a wide string of its own; NULL for none.
static LPWSTR build_working_directory(const char *working_directory)
{
    if (working_directory == NULL)
    {
        return NULL;
    }

    return utf8_to_wide(working_directory);
}

#endif
