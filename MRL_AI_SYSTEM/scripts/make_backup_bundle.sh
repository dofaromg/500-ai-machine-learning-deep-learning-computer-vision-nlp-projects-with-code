#!/usr/bin/env bash
# origin_signature: MrLiouWord
# Build a reproducible, signed backup bundle of the MRL_AI_SYSTEM subtree
# for upload to the external 雲母體備份存檔 layer.
#
# Produces, under $OUT_DIR (default: <scratchpad>/mrl_backup):
#   MRL_AI_SYSTEM-<utc-stamp>-<short-sha>.tar.gz   deterministic archive
#   MRL_AI_SYSTEM-<utc-stamp>-<short-sha>.manifest.txt  plaintext manifest
#   MRL_AI_SYSTEM-<utc-stamp>-<short-sha>.sha256   whole-archive digest
#
# Determinism knobs:
#   - gnu tar --sort=name, --mtime set to the committed tree time
#   - owner/group zeroed; numeric permissions preserved
#   - gzip -n (no filename/timestamp in gzip header)
#   - per-file sha256 sorted by path in the manifest
#
# Scope: MRL_AI_SYSTEM/** only. No .git, no node_modules, no __pycache__.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
SUBTREE_REL="MRL_AI_SYSTEM"

OUT_DIR="${OUT_DIR:-${TMPDIR:-/tmp}/mrl_backup}"
mkdir -p "$OUT_DIR"

cd "$REPO_ROOT"

GIT_SHA="$(git rev-parse HEAD)"
GIT_SHORT="$(git rev-parse --short=12 HEAD)"
TREE_SHA="$(git rev-parse "HEAD:$SUBTREE_REL")"
COMMIT_EPOCH="$(git log -1 --format=%ct)"
UTC_STAMP="$(date -u -d "@$COMMIT_EPOCH" +%Y%m%dT%H%M%SZ)"

BASE="MRL_AI_SYSTEM-${UTC_STAMP}-${GIT_SHORT}"
ARCHIVE="$OUT_DIR/${BASE}.tar.gz"
MANIFEST="$OUT_DIR/${BASE}.manifest.txt"
DIGEST="$OUT_DIR/${BASE}.sha256"

# --- Collect the exact file list from the git index to avoid untracked drift.
FILE_LIST="$(mktemp)"
trap 'rm -f "$FILE_LIST"' EXIT
git ls-files -z -- "$SUBTREE_REL" > "$FILE_LIST"
FILE_COUNT="$(tr -c -d '\0' < "$FILE_LIST" | wc -c)"

# --- Deterministic archive (requires GNU tar).
LC_ALL=C \
tar \
  --sort=name \
  --mtime="@$COMMIT_EPOCH" \
  --owner=0 --group=0 --numeric-owner \
  --format=ustar \
  --null --files-from="$FILE_LIST" \
  -cf - \
  | gzip -n -9 > "$ARCHIVE"

ARCHIVE_SIZE="$(stat -c %s "$ARCHIVE")"
ARCHIVE_SHA="$(sha256sum "$ARCHIVE" | awk '{print $1}')"

# --- Manifest: origin_signature + git coords + per-file sha256, sorted.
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
  LC_ALL=C xargs -0 -a "$FILE_LIST" sha256sum | LC_ALL=C sort -k2
} > "$MANIFEST"

echo "$ARCHIVE_SHA  $(basename "$ARCHIVE")" > "$DIGEST"

echo "$ARCHIVE"
echo "$MANIFEST"
echo "$DIGEST"
