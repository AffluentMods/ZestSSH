## 0.4.2, as vendored in ZestSSH
* Windows: the command line is built with each argument quoted the way
  CommandLineToArgvW and the C runtime read it back, the program's path in
  double quotes (a path with spaces is one), and the program no longer given
  its own path again as its first argument. The command line, the environment
  and the working directory are converted from UTF-8 (they were widened byte
  by byte, ASCII only). One that does not convert fails the start with an
  error instead of starting without it. src/flutter_pty_win_command.h;
  checked by test/windows/command_line_test.c.
* Nothing else changed: macOS, Linux, Android and iOS are as published.

## 0.4.2
* Fix Linux compile error, thanks [@mengyanshou].

## 0.4.1
* Fix compile warning, thanks [@mengyanshou].

## 0.4.0
* Update to Dart3

## 0.3.1
* Update deps

## 0.3.0

* Fixes ignored working directory parameter for Unix [#3], thanks [@devmil].
* Support setting Windows environmental variable and working directory.

## 0.2.0

* Add optional read acknowledge [#2], thanks [@devmil].

## 0.1.1

* Update README

## 0.1.0

* Windows support.
* Support getting exit code

## 0.0.7

* Work on Linux #1
* Work on Android

## 0.0.6

* Flutter >=2.12.0

## 0.0.5

* Fix README syntax

## 0.0.4

* Support resizing of the pty

## 0.0.3

* Support passing env vars
## 0.0.2

* Support passing arguments
## 0.0.1

* Initial release

[#2]: https://github.com/TerminalStudio/flutter_pty/pull/2
[#3]: https://github.com/TerminalStudio/flutter_pty/pull/3

[@devmil]: https://github.com/devmil
[@mengyanshou]: https://github.com/mengyanshou