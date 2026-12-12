#!/bin/bash
# Run from a clone with upstream=HKUDS/DeepTutor, origin=your fork.
# sync merges locally only. Push the personal branch after checking the build.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd -P)
branch=personal/chatgpt-plan
[[ $(git branch --show-current) == "$branch" && -z $(git status --porcelain) ]] || {
  echo "Use a clean $branch checkout." >&2; exit 1;
}
case ${1:-build} in
  sync)
    state=$(gh api repos/HKUDS/DeepTutor/pulls/2885 --jq 'if .merged then "merged" else .state end')
    if [[ "$state" != open ]]; then
      echo "PR 2885 is $state. Check for a published desktop release with ChatGPT Plan before switching."
      exit 0
    fi
    git fetch upstream refs/heads/dev:refs/remotes/upstream/dev
    git fetch upstream refs/pull/2885/head
    pr=$(git rev-parse FETCH_HEAD)
    git cat-file -e "$pr^{commit}"
    git merge --no-edit -m 'chore: 同步 DeepTutor 开发分支' upstream/dev
    git merge --no-edit -m 'feat: 同步 ChatGPT Plan 授权改动' "$pr"
    exit 0 ;;
  build|assemble) ;;
  *) echo 'Usage: bash scripts/personal-macos.sh [sync|build]' >&2; exit 2 ;;
esac
[[ $(uname -sm) == 'Darwin arm64' ]]
export npm_config_audit=false npm_config_fund=false
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
unset OPEN_DEEPTUTOR_SIGNING_KEY APPLE_SIGNING_IDENTITY
export DEEPTUTOR_SOURCE="$root"
desktop="$root/apps/desktop"
cache="$HOME/.local/share/deeptutor-plan"
mkdir -p "$cache"
if [[ ! -x "$cache/tools/bin/uv" ]]; then
  uv venv "$cache/tools"
  uv pip install --python "$cache/tools/bin/python" 'uv==0.13.15'
fi
export PATH="$cache/tools/bin:$PATH"
# Work on a fresh copy. Upstream's --new-key writes its public key into assets.
# Documents file providers may add FinderInfo to .app during codesign.
mkdir -p "$HOME/Applications/.tmp"
stage=$(mktemp -d "$HOME/Applications/.tmp/deeptutor-plan.XXXXXX")
trap 'cd "$root"; python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$stage"' EXIT
git archive HEAD apps/desktop LICENSE | tar xf - -C "$stage"
cd "$stage/apps/desktop"
mkdir .local
mkdir -p "$desktop/.local/macos-arm64"
ln -s "$desktop/.local/macos-arm64" .local/macos-arm64
python3 - "$(git -C "$root" rev-list --count HEAD)" <<'PY'
import sys
from pathlib import Path
def patch(file, before, after):
    path = Path(file)
    text = path.read_text()
    if text.count(before) != 1:
        raise SystemExit(f"Check upstream changes in {file} before packaging")
    path.write_text(text.replace(before, after))
patch("src/main.mjs", "app.setName('Open DeepTutor')", "app.setName('DeepTutor Plan')")
patch("src/main.mjs", "app.getPath('appData'), 'Open DeepTutor'", "app.getPath('appData'), 'DeepTutor Plan'")
patch("scripts/lib/stage.mjs", "name: 'Open DeepTutor', appBundleId: 'org.deeptutor.open-desktop'",
      "name: 'DeepTutor Plan', appBundleId: 'local.deeptutor.personal-plan'")
patch("scripts/lib/macos.mjs", "path.join(built, 'Open DeepTutor.app')", "path.join(built, 'DeepTutor Plan.app')")
patch("scripts/lib/macos.mjs", "path.join(dmgStage, 'Open DeepTutor.app')", "path.join(dmgStage, 'DeepTutor Plan.app')")
# Include a monotonic local revision in the signed manifest. Keep the upstream
# version comparison, signature checks and failed-upgrade fallback intact.
patch("scripts/seal-runtime.mjs", "const manifest = {", "const manifest = { personalRevision: %d," % int(sys.argv[1]))
patch("src/bundles.mjs", "  return false;\n}\n\n/**\n * Decide what boot()",
      "  return candidate.coreVersion === current.coreVersion && "
      "(candidate.personalRevision ?? 0) > (current.personalRevision ?? 0);\n}\n\n/**\n * Decide what boot()")
PY
npm ci --no-audit --no-fund
npm run check
args=(--target macos-arm64)
if [[ -f "$cache/signing-private.pem" ]]; then
  ln -s "$cache/signing-private.pem" .local/signing-private.pem
  cp "$cache/runtime-public.pem" assets/runtime-public.pem
else
  args+=(--new-key)
fi
# Resume an already compiled snapshot only if the application sources match.
if [[ ${1:-build} == assemble ]]; then
  snapshot=$(cat .local/macos-arm64/build/BUILD_COMMIT)
  git -C "$root" diff --quiet "$snapshot" HEAD -- . ':!scripts/personal-macos.sh'
  [[ -d .local/macos-arm64/build/web/.next/standalone ]]
  args+=(--assemble)
fi
npm run build:runtime -- "${args[@]}"
if [[ ! -e "$cache/signing-private.pem" ]]; then
  cp assets/runtime-public.pem "$cache/runtime-public.pem"
  mv .local/signing-private.pem "$cache/signing-private.pem"
fi
npm run smoke -- --target macos-arm64
npm run package -- --target macos-arm64
dest="$HOME/Applications/DeepTutor Builds/personal-$(git -C "$root" rev-parse --short HEAD)"
mkdir -p "$HOME/Applications/DeepTutor Builds"
if [[ -e "$dest" ]]; then dest="$dest-$(date +%Y%m%d%H%M%S)"; fi
mv out "$dest"
echo "Build output: $dest"
