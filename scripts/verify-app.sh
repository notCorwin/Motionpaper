#!/bin/sh
set -eu

motionpaper_app=${1:-dist/Motionpaper.app}
motionpaper_executable="$motionpaper_app/Contents/MacOS/Motionpaper"
motionpaper_info="$motionpaper_app/Contents/Info.plist"

[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$motionpaper_info")" = "14.0" ] || {
    echo "error: the app bundle must support macOS 14.0" >&2
    exit 1
}
[ "$(/usr/bin/plutil -extract LSUIElement raw -expect bool "$motionpaper_info")" = "true" ] || {
    echo "error: the app bundle must enable LSUIElement for background operation" >&2
    exit 1
}

motionpaper_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$motionpaper_info")
motionpaper_bundle_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$motionpaper_info")
motionpaper_commit=$(/usr/libexec/PlistBuddy -c 'Print :MotionpaperCommit' "$motionpaper_info")
motionpaper_repository_url=$(/usr/libexec/PlistBuddy -c 'Print :MotionpaperRepositoryURL' "$motionpaper_info")
[ "$motionpaper_version" = "$motionpaper_bundle_version" ] || {
    echo "error: CFBundleShortVersionString and CFBundleVersion must match" >&2
    exit 1
}
case "$motionpaper_version" in *[!0-9.]*|.*|*.) echo "error: invalid three-part bundle version" >&2; exit 1 ;; esac
case "$motionpaper_version" in *.*.*) ;; *) echo "error: invalid three-part bundle version" >&2; exit 1 ;; esac
motionpaper_major=${motionpaper_version%%.*}
motionpaper_remainder=${motionpaper_version#*.}
motionpaper_minor=${motionpaper_remainder%%.*}
motionpaper_patch=${motionpaper_remainder#*.}
case "$motionpaper_patch" in *.*) echo "error: invalid three-part bundle version" >&2; exit 1 ;; esac
for motionpaper_component in "$motionpaper_major" "$motionpaper_minor" "$motionpaper_patch"; do
    case "$motionpaper_component" in ''|*[!0-9]*) echo "error: invalid three-part bundle version" >&2; exit 1 ;; esac
    [ "$motionpaper_component" = 0 ] || case "$motionpaper_component" in 0*) echo "error: leading zero in bundle version" >&2; exit 1 ;; esac
done
case "$motionpaper_commit" in *[!0-9a-f]*|'') echo "error: invalid MotionpaperCommit metadata" >&2; exit 1 ;; esac
[ "${#motionpaper_commit}" -eq 40 ] || { echo "error: invalid MotionpaperCommit metadata" >&2; exit 1; }
case "$motionpaper_repository_url" in https://github.com/*/*) ;; *) echo "error: invalid MotionpaperRepositoryURL metadata" >&2; exit 1 ;; esac
motionpaper_repository=${motionpaper_repository_url#https://github.com/}
case "$motionpaper_repository" in
    */*/*|/*|*/|''|*[!A-Za-z0-9_./-]*) echo "error: invalid MotionpaperRepositoryURL metadata" >&2; exit 1 ;;
    */*) ;;
    *) echo "error: invalid MotionpaperRepositoryURL metadata" >&2; exit 1 ;;
esac

for motionpaper_locale in en zh-Hans; do
    motionpaper_strings="$motionpaper_app/Contents/Resources/$motionpaper_locale.lproj/Localizable.strings"
    [ -f "$motionpaper_strings" ] || {
        echo "error: missing localization file: $motionpaper_strings" >&2
        exit 1
    }
    /usr/bin/plutil -lint -s "$motionpaper_strings"
done

[ -x "$motionpaper_executable" ] || {
    echo "error: missing executable: $motionpaper_executable" >&2
    exit 1
}
motionpaper_archs=${MOTIONPAPER_ARCHS:-"arm64 x86_64"}
for motionpaper_arch in $motionpaper_archs; do
    xcrun lipo "$motionpaper_executable" -verify_arch "$motionpaper_arch"
    if ! xcrun vtool -show-build -arch "$motionpaper_arch" "$motionpaper_executable" |
        awk '$1 == "platform" && $2 == "MACOS" { macos = 1 } $1 == "minos" { minos = $2 } END { exit !(macos && minos == "14.0") }'; then
        echo "error: $motionpaper_executable ($motionpaper_arch) must target macOS 14.0" >&2
        exit 1
    fi
    if ! xcrun otool -l -arch "$motionpaper_arch" "$motionpaper_executable" |
        awk '
            $1 == "cmd" { command = $2 }
            $1 == "name" && $2 ~ /Wallpaper[.]framework/ {
                found = 1
                if (command == "LC_LOAD_WEAK_DYLIB") weak = 1
                else strong = 1
            }
            END { exit !(found && weak && !strong) }
        '; then
        echo "error: Wallpaper.framework must be weak-linked for $motionpaper_arch" >&2
        exit 1
    fi
    if ! xcrun nm -m -arch "$motionpaper_arch" "$motionpaper_executable" |
        awk '
            /\(undefined\).*Wallpaper.*takeIdle/ {
                count++
                if ($0 !~ /weak external/) strong = 1
            }
            END { exit !(count == 2 && !strong) }
        '; then
        echo "error: the Swift wallpaper method and async descriptor must be weak imports for $motionpaper_arch" >&2
        exit 1
    fi
done

/usr/bin/codesign --verify --all-architectures --deep --strict "$motionpaper_app"
