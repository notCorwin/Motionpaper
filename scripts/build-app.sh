#!/bin/sh
set -eu
motionpaper_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$motionpaper_root"
motionpaper_configuration=${1:-release}
case "$motionpaper_configuration" in debug|release) ;; *) exit 2 ;; esac

motionpaper_source_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)
motionpaper_version=${MOTIONPAPER_VERSION:-$motionpaper_source_version}
motionpaper_valid_version() {
    motionpaper_candidate=$1
    case "$motionpaper_candidate" in *[!0-9.]*|.*|*.) return 1 ;; esac
    case "$motionpaper_candidate" in *.*.*)
        motionpaper_major=${motionpaper_candidate%%.*}
        motionpaper_remainder=${motionpaper_candidate#*.}
        motionpaper_minor=${motionpaper_remainder%%.*}
        motionpaper_patch=${motionpaper_remainder#*.}
        case "$motionpaper_patch" in *.*) return 1 ;; esac
        for motionpaper_component in "$motionpaper_major" "$motionpaper_minor" "$motionpaper_patch"; do
            case "$motionpaper_component" in ''|*[!0-9]*) return 1 ;; esac
            [ "$motionpaper_component" = 0 ] || case "$motionpaper_component" in 0*) return 1 ;; esac
        done
        ;;
        *) return 1 ;;
    esac
}
motionpaper_valid_version "$motionpaper_version" || {
    echo "error: release version must be three non-leading-zero numeric components: $motionpaper_version" >&2
    exit 1
}
motionpaper_commit=$(git rev-parse HEAD)
case "$motionpaper_commit" in *[!0-9a-f]*|'') echo "error: expected a lowercase full git commit hash" >&2; exit 1 ;; esac
[ "${#motionpaper_commit}" -eq 40 ] || { echo "error: expected a lowercase full git commit hash" >&2; exit 1; }

motionpaper_repository=${GITHUB_REPOSITORY:-}
if [ -z "$motionpaper_repository" ]; then
    motionpaper_origin=$(git remote get-url origin 2>/dev/null || true)
    case "$motionpaper_origin" in
        https://github.com/*|ssh://git@github.com/*) motionpaper_repository=${motionpaper_origin#*github.com/} ;;
        git@github.com:*) motionpaper_repository=${motionpaper_origin#git@github.com:} ;;
        *) echo "error: set GITHUB_REPOSITORY or configure a GitHub origin" >&2; exit 1 ;;
    esac
    motionpaper_repository=${motionpaper_repository%.git}
fi
case "$motionpaper_repository" in
    */*/*|/*|*/|''|*[!A-Za-z0-9_./-]*) echo "error: invalid GitHub repository slug: $motionpaper_repository" >&2; exit 1 ;;
    */*) ;;
    *) echo "error: expected GITHUB_REPOSITORY in owner/repository form" >&2; exit 1 ;;
esac

motionpaper_repository_url="https://github.com/$motionpaper_repository"
motionpaper_archs=${MOTIONPAPER_ARCHS:-"arm64 x86_64"}
motionpaper_build_arm64=0
motionpaper_build_x86_64=0
for motionpaper_arch in $motionpaper_archs; do
    case "$motionpaper_arch" in
        arm64) motionpaper_build_arm64=1 ;;
        x86_64) motionpaper_build_x86_64=1 ;;
        *) echo "error: unsupported architecture in MOTIONPAPER_ARCHS: $motionpaper_arch" >&2; exit 1 ;;
    esac
done
if [ "$motionpaper_build_arm64" -eq 0 ] && [ "$motionpaper_build_x86_64" -eq 0 ]; then
    echo "error: MOTIONPAPER_ARCHS must specify at least one architecture (arm64 or x86_64)" >&2
    exit 1
fi

motionpaper_x86_64_scratch="$motionpaper_root/.build/x86_64-scratch"
mkdir -p .build/icon-tools

motionpaper_arm64_pid=
if [ "$motionpaper_build_arm64" -eq 1 ]; then
    swift build -c "$motionpaper_configuration" --arch arm64 &
    motionpaper_arm64_pid=$!
fi

motionpaper_x86_64_pid=
if [ "$motionpaper_build_x86_64" -eq 1 ]; then
    swift build -c "$motionpaper_configuration" --arch x86_64 --scratch-path "$motionpaper_x86_64_scratch" &
    motionpaper_x86_64_pid=$!
fi

motionpaper_icon_pid=
if [ ! -f .build/icon-tools/GenerateIcon ] || [ Tools/GenerateIcon.swift -nt .build/icon-tools/GenerateIcon ]; then
    xcrun swiftc -swift-version 6 Tools/GenerateIcon.swift -o .build/icon-tools/GenerateIcon &
    motionpaper_icon_pid=$!
fi

motionpaper_build_status=0
if [ -n "$motionpaper_arm64_pid" ]; then
    wait "$motionpaper_arm64_pid" || motionpaper_build_status=$?
fi
if [ -n "$motionpaper_x86_64_pid" ]; then
    wait "$motionpaper_x86_64_pid" || motionpaper_build_status=$?
fi
if [ -n "$motionpaper_icon_pid" ]; then
    wait "$motionpaper_icon_pid" || motionpaper_build_status=$?
fi
[ "$motionpaper_build_status" -eq 0 ] || exit "$motionpaper_build_status"

motionpaper_arm64_bin="$motionpaper_root/.build/arm64-apple-macosx/$motionpaper_configuration"
if [ "$motionpaper_build_arm64" -eq 1 ] && [ ! -x "$motionpaper_arm64_bin/Motionpaper" ]; then
    motionpaper_arm64_bin=$(swift build -c "$motionpaper_configuration" --arch arm64 --show-bin-path)
fi
motionpaper_x86_64_bin="$motionpaper_x86_64_scratch/x86_64-apple-macosx/$motionpaper_configuration"
if [ "$motionpaper_build_x86_64" -eq 1 ] && [ ! -x "$motionpaper_x86_64_bin/Motionpaper" ]; then
    motionpaper_x86_64_bin=$(swift build -c "$motionpaper_configuration" --arch x86_64 --scratch-path "$motionpaper_x86_64_scratch" --show-bin-path)
fi

motionpaper_app="$motionpaper_root/dist/Motionpaper.app"
rm -rf "$motionpaper_app"
mkdir -p "$motionpaper_app/Contents/MacOS" "$motionpaper_app/Contents/Resources"
motionpaper_executable="$motionpaper_app/Contents/MacOS/Motionpaper"
if [ "$motionpaper_build_arm64" -eq 1 ] && [ "$motionpaper_build_x86_64" -eq 1 ]; then
    xcrun lipo -create "$motionpaper_arm64_bin/Motionpaper" "$motionpaper_x86_64_bin/Motionpaper" -output "$motionpaper_executable"
elif [ "$motionpaper_build_arm64" -eq 1 ]; then
    cp "$motionpaper_arm64_bin/Motionpaper" "$motionpaper_executable"
else
    cp "$motionpaper_x86_64_bin/Motionpaper" "$motionpaper_executable"
fi
chmod 755 "$motionpaper_executable"
cp Support/Info.plist "$motionpaper_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $motionpaper_version" "$motionpaper_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $motionpaper_version" "$motionpaper_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :MotionpaperCommit $motionpaper_commit" "$motionpaper_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :MotionpaperRepositoryURL $motionpaper_repository_url" "$motionpaper_app/Contents/Info.plist"
cp -R Support/Localization/en.lproj Support/Localization/zh-Hans.lproj "$motionpaper_app/Contents/Resources/"
if [ ! -f .build/icon-tools/AppIcon.icns ] || [ ! -f .build/icon-tools/StatusIcon.png ] || \
   [ .build/icon-tools/GenerateIcon -nt .build/icon-tools/AppIcon.icns ] || \
   [ assets/AppIcon.png -nt .build/icon-tools/AppIcon.icns ]; then
    .build/icon-tools/GenerateIcon assets/AppIcon.png .build/icon-tools
    /usr/bin/iconutil -c icns .build/icon-tools/AppIcon.iconset -o .build/icon-tools/AppIcon.icns
fi
cp .build/icon-tools/AppIcon.icns "$motionpaper_app/Contents/Resources/AppIcon.icns"
cp .build/icon-tools/StatusIcon.png "$motionpaper_app/Contents/Resources/StatusIcon.png"
motionpaper_sign_identity=${CODESIGN_IDENTITY:--}
/usr/bin/codesign --force --sign "$motionpaper_sign_identity" --identifier local.motionpaper.app "$motionpaper_app"
MOTIONPAPER_ARCHS="$motionpaper_archs" sh scripts/verify-app.sh "$motionpaper_app"
echo "$motionpaper_app"
