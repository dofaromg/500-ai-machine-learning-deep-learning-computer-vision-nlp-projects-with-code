#!/usr/bin/env bash
# origin_signature: MrLiouWord
# Build a reproducible, signed backup bundle of the MRL_AI_SYSTEM subtree
# for upload to the external 雲母體備份存檔 layer.
#
# Produces, under $OUT_DIR (default: ${TMPDIR:-/tmp}/mrl_backup):
#   MRL_AI_SYSTEM-<utc-stamp>-<short-sha>.tar.gz      deterministic archive
#   MRL_AI_SYSTEM-<utc-stamp>-<short-sha>.manifest.txt plaintext manifest
#   MRL_AI_SYSTEM-<utc-stamp>-<short-sha>.sha256      whole-archive digest
#
# Determinism design:
#   - Contents come from raw tree blobs via `git ls-tree` + `git cat-file
#     blob`, so the archive and per-file hashes reflect ONLY what is
#     committed. Uncommitted edits in the working tree never leak in,
#     AND .gitattributes export rules (`export-ignore`, `text`, etc.) and
#     host line-ending settings (`core.autocrlf`) do NOT apply — the
#     stored bytes are exactly the committed blob.
#   - GNU tar normalises order (--sort=name), times (--mtime=@commit_epoch),
#     ownership (--owner=0 --group=0 --numeric-owner), and modes
#     (--mode='u=rwX,go=rX' → 0644/0755 from the tree's real modes,
#     independent of the caller's umask or local chmod).
#   - gzip -n drops the gzip header filename and timestamp.
#   - Per-file sha256 in the manifest is sorted by path under LC_ALL=C.
#
# Scope: MRL_AI_SYSTEM/** only. No .git, no node_modules, no __pycache__.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
SUBTREE_REL="MRL_AI_SYSTEM"

# Resolve OUT_DIR to an absolute path BEFORE changing directories.
# Otherwise a relative OUT_DIR is created in the caller's CWD but
# later writes resolve relative to REPO_ROOT, landing in a different
# directory (or silently going to a stale one).
OUT_DIR="${OUT_DIR:-${TMPDIR:-/tmp}/mrl_backup}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

cd "$REPO_ROOT"

GIT_SHA="$(git rev-parse HEAD)"
GIT_SHORT="$(git rev-parse --short=12 HEAD)"
TREE_SHA="$(git rev-parse "HEAD:$SUBTREE_REL")"
COMMIT_EPOCH="$(git log -1 --format=%ct)"
UTC_STAMP="$(date -u -d "@$COMMIT_EPOCH" +%Y%m%dT%H%M%SZ)"

BASE="${SUBTREE_REL}-${UTC_STAMP}-${GIT_SHORT}"
ARCHIVE="$OUT_DIR/${BASE}.tar.gz"
MANIFEST="$OUT_DIR/${BASE}.manifest.txt"
DIGEST="$OUT_DIR/${BASE}.sha256"

# --- Stage the committed tree in a scratch directory so the archive
#     and per-file hashes never reflect uncommitted working-tree edits.
#     Use raw blobs (`git ls-tree` + `git cat-file blob`) instead of
#     `git archive`, because `git archive` applies .gitattributes export
#     rules (`export-ignore`, `text`) and can convert line endings under
#     `core.autocrlf`; raw-blob extraction is byte-identical to the
#     committed tree on every host. Executable bit comes from the tree
#     mode (100755 vs 100644); symlinks (120000) are recreated as
#     symlinks. Submodules (160000 gitlink) are left out deliberately
#     (no recursive fetch here).
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
git ls-tree -r -z "HEAD:${SUBTREE_REL}" | \
while IFS= read -r -d '' entry; do
  header="${entry%%$'\t'*}"       # "<mode> <type> <hash>"
  entry_path="${entry#*$'\t'}"     # path within the subtree
  entry_mode="${header%% *}"
  rest="${header#* }"
  entry_type="${rest%% *}"
  entry_hash="${rest##* }"
  [ "$entry_type" = "blob" ] || continue
  target="${STAGING}/${SUBTREE_REL}/${entry_path}"
  mkdir -p -- "$(dirname -- "$target")"
  if [ "$entry_mode" = "120000" ]; then
    ln -s -- "$(git cat-file blob "$entry_hash")" "$target"
  else
    git cat-file blob "$entry_hash" > "$target"
    if [ "$entry_mode" = "100755" ]; then
      chmod 0755 -- "$target"
    else
      chmod 0644 -- "$target"
    fi
  fi
done

# --- Deterministic archive from the staging copy.
LC_ALL=C tar \
  --sort=name \
  --mtime="@$COMMIT_EPOCH" \
  --owner=0 --group=0 --numeric-owner \
  --mode='u=rwX,go=rX' \
  --format=ustar \
  -C "$STAGING" \
  -cf - "$SUBTREE_REL" \
  | gzip -n -9 > "$ARCHIVE"

ARCHIVE_SIZE="$(stat -c %s "$ARCHIVE")"
ARCHIVE_SHA="$(sha256sum "$ARCHIVE" | awk '{print $1}')"

# --- Per-file sha256 from staging (same source as the archive).
FILE_LIST="$(mktemp)"
( cd "$STAGING" && find "$SUBTREE_REL" -type f -print0 ) > "$FILE_LIST"
FILE_COUNT="$(tr -c -d '\0' < "$FILE_LIST" | wc -c)"

{
  echo "origin_signature: MrLiouWord"
  echo "scope:            $SUBTREE_REL"
  echo "git_commit:       $GIT_SHA"
  echo "git_tree:         $TREE_SHA"
  echo "commit_epoch_utc: $COMMIT_EPOCH"
  echo "built_at_utc:     $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "file_count:       $FILE_COUNT"
  echo "archive_name:     $(basename "$ARCHIVE")"
  echo "archive_bytes:    $ARCHIVE_SIZE"
  echo "archive_sha256:   $ARCHIVE_SHA"
  echo "---"
  echo "sha256  path"
  ( cd "$STAGING" && LC_ALL=C xargs -0 -a "$FILE_LIST" sha256sum | LC_ALL=C sort -k2 )
} > "$MANIFEST"

rm -f "$FILE_LIST"

echo "$ARCHIVE_SHA  $(basename "$ARCHIVE")" > "$DIGEST"

echo "$ARCHIVE"
echo "$MANIFEST"
echo "$DIGEST"
