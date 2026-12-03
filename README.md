# repeto

A small, offline spaced repetition app for Android. Write down what you want
to remember, and repeto brings it back at the right time: 3 days, 9 days,
1 month and 2 months after you added it.

No account, no internet connection, no ads. Your notes stay on your phone.

## Where the idea comes from

repeto started from Derek Sivers' article
[Memorizing a programming language using spaced repetition software](https://sive.rs/srs)
(2013). He describes how he learned a programming language by breaking it
into small facts and reviewing each one at growing intervals, just before he
would forget it. Each review makes the memory last longer, until the fact is
practically permanent. It takes him about 20 minutes a day.

repeto keeps that idea and drops everything else: there are no decks, no
grading and no settings. You add a short note, and it comes back at the same
growing intervals every time: 3 days, 9 days, 1 month and 2 months after
you added it.

## Who is it for

- **Anyone who wants to try spaced repetition**: the method described in
  [Derek Sivers' article](https://sive.rs/srs), without learning a
  complicated tool first.
- **Students**: definitions, formulas, dates, anything you need to recall
  in an exam weeks later.
- **Language learners**: new words and phrases. With a hint like
  `define: serendipity`, the word becomes a link to its definition, so a
  review takes a single tap.
- **Everyone else**: links you want to read again, short reminders, things
  you learned today and don't want to lose.

## How it works

- **Memo**: Write a memo of up to 250 characters. Search your memos and
  page through them, 30 per page.
- **Today**: Lists the memos due for review today, i.e. the ones added
  3, 9, 30 or 60 days ago. Each card has five dots: one for the day you
  added it and one for each review day, filled as they pass. Tapping a card
  marks it as reviewed for the day.
- **Hints**: Turn a line of the form `prefix: text` into a link.
  - Two hints come built in: `define:` opens a Google definition search and
    `link:` makes a plain URL clickable.
  - You can add your own. In a hint's URL, `{q}` is replaced by the
    URL-encoded text and `{raw}` by the text as it is.
  - The eye icon on Today and Memo shows or hides the prefixes.
- **Reminders**: The app checks for due memos every 10 minutes between
  09:00 and 22:00. If there is one you have not reviewed yet, it sends a
  notification for that memo.
  - The reminders come one at a time, spread over the day, not as one long
    list.
  - Tapping a notification opens the memo's link, or the app if the memo
    has no link.
- **Cleanup**: A memo is deleted automatically 61 days after it was added,
  once its last review is behind it.

## Installation

repeto is not in the Play Store yet. Until it is, install it from the APK
file:

1. On your Android phone, open the **Releases** page of this repository and
   download the latest `repeto-<version>.apk` (for example `repeto-0.1.apk`).
2. Open the downloaded file. Android will ask whether your browser or file
   manager may install apps. Allow it ("Install unknown apps"), then go back
   and tap **Install**.
3. Open repeto. On Android 13 and later, allow notifications when asked, so
   that reminders can reach you.

**Requirements:** Android 7.0 or later, 64-bit ARM (arm64-v8a), which covers
almost every phone from the last several years.

**Updates:** Install the newer APK over the old one; your memos are kept.
When repeto reaches the Play Store, you will need to uninstall the APK
version first. The two versions are signed differently, so Android will not
install one over the other.

## Making reminders work

On many phones reminders work without any setup. Some manufacturers
(TCL, Xiaomi, Huawei, Samsung and others) stop apps aggressively to save
battery. An app that the phone has stopped cannot send reminders until you
open it again. If your reminders do not arrive:

1. **Allow auto-start / background activity for repeto.**
   - On TCL phones, open **Smart Manager → Auto-start** and turn repeto on.
   - Other brands have the same setting under names like *Battery*,
     *App launch* or *Background activity*.
   - [dontkillmyapp.com](https://dontkillmyapp.com) has instructions for
     most brands.
2. **Lock repeto in the recent apps screen**, if your phone offers it. Open
   recent apps and tap the padlock above repeto's card. A locked app
   survives **Clear all**.
3. **Don't swipe repeto away** from the recent apps screen. Leave it with
   the Home button instead.
   - On some phones (TCL, for example) swiping an app's card away stops it
     completely, even when it is locked.
   - Opening repeto once brings the reminders back.

## Tech stack

repeto is a native app written in Zig. The same code runs on Android and on
desktop Linux, which is used for development and testing.

| Part | Used for |
|---|---|
| [Zig](https://ziglang.org) 0.17.1 | Language and build system |
| [LVGL](https://lvgl.io) 9.6 | User interface |
| [SDL3](https://libsdl.org) | Window, input, clipboard and the Android activity (via [allyourcodebase/SDL](https://github.com/allyourcodebase/SDL)) |
| [SQLite](https://sqlite.org) | Local database |
| Java (a few small classes) | Android-only parts: opening links, reminders, notifications |
| Android NDK 28, Gradle 8.12, JDK 17 | Building the APK |
| [Montserrat](https://fonts.google.com/specimen/Montserrat) | Font (SIL Open Font License) |
| [Font Awesome Free](https://fontawesome.com) | Icons |

## Building from source

The project lives in the `repeto/` directory.

Desktop (Linux):

```sh
cd repeto
zig build          # builds zig-out/bin/repeto
zig build test     # unit tests
zig build run      # runs the app
```

Android (needs the Android SDK, NDK 28 and JDK 17):

```sh
cd repeto
android/build_native.sh            # native libraries (arm64-v8a by default)
cd android
JAVA_HOME=$HOME/.local/jdk-17 ANDROID_HOME=$HOME/Android/Sdk \
  ./gradlew --no-daemon assembleRelease
```

The APK is written to `android/app/build/outputs/apk/release/repeto-<version>.apk`
(the version is `versionName` in `android/app/build.gradle`). A release
build is signed only when a signing configuration is present; see
`android/app/build.gradle`.

`repeto/CLAUDE.md` has more detail on testing and on the Android and SDL
workarounds.

---

Built with [Claude Code](https://claude.com/claude-code) in a few days. I
defined the features and requirements, chose the tools (Zig, LVGL, SDL3,
SQLite), reviewed the results and tested the app; Claude wrote most of the code.

I think Zig is one of the best languages for programming with AI. The language
is small and explicit, and the compiler catches mistakes early, so problems
show up at build time instead of on the phone. Above all, Zig uses C libraries
directly, with no bindings to write or maintain. LVGL, SDL3 and SQLite are
plain C, and repeto calls them as they are. Zig can call any C
library, so building with AI we never got stuck: whenever we needed
something unusual, there was always a C library that did it.

## License

repeto is released under the [MIT License](LICENSE). The bundled fonts keep
their own licenses: see `repeto/assets/Montserrat-OFL.txt` and
`repeto/assets/FontAwesome-LICENSE.txt`.
