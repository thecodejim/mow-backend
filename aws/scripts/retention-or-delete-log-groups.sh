#!/bin/bash
# retention-or-delete-log-groups.sh
# Sets retention on all CloudWatch Log Groups to N days across ALL regions for a given AWS profile.
# Optionally deletes empty log groups when DELETE_EMPTY=1.
# Supports DRY_RUN (default = safe) similar to other scripts.
#
# Usage:
#   ./retention-or-delete-log-groups.sh <aws-profile> [retentionDays]
#   DRY_RUN=0 ./retention-or-delete-log-groups.sh admin-cli-sso 30
#   DRY_RUN=0 DELETE_EMPTY=1 ./retention-or-delete-log-groups.sh admin-cli-sso 14
#
# Notes:
# - Iterates all regions from `aws ec2 describe-regions`.
# - Sets retention on every discovered log group.
# - If DELETE_EMPTY=1, deletes groups whose storedBytes == 0 after setting retention.
# - With DRY_RUN=1 (default), it ONLY prints actions; DRY_RUN=0 applies them.

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile> [retentionDays]"
  exit 1
fi

PROFILE="$1"
RETENTION="${2:-30}"
DRY="${DRY_RUN:-1}"
DELETE_EMPTY="${DELETE_EMPTY:-0}"

printf "🔧 Setting CloudWatch Logs retention to %s day(s) using profile: %s\n" "$RETENTION" "$PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT modify or delete. Set DRY_RUN=0 to actually apply changes."
[[ "$DELETE_EMPTY" == "1" ]] && echo "🧹 DELETE_EMPTY=1: will delete empty log groups (storedBytes == 0)."

# Fetch regions for the given profile
REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text --profile "$PROFILE")

if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

TOTAL_GROUPS=0
TOTAL_UPDATED=0
TOTAL_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"

  set +e
  LGS=$(aws logs describe-log-groups \
    --region "$r" --profile "$PROFILE" \
    --query 'logGroups[].logGroupName' --output text 2>/dev/null)
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  if [[ -z "${LGS// /}" ]]; then
    echo "  (none)"
    continue
  fi

  # Iterate groups
  for lg in $LGS; do
    TOTAL_GROUPS=$((TOTAL_GROUPS + 1))
    echo "  • $lg"
    if [[ "$DRY" != "0" ]]; then
      echo "    ↪️  would set retention to $RETENTION days"
    else
      set +e
      aws logs put-retention-policy \
        --log-group-name "$lg" \
        --retention-in-days "$RETENTION" \
        --region "$r" --profile "$PROFILE" >/dev/null 2>&1
      A_STATUS=$?
      set -e
      if [[ $A_STATUS -eq 0 ]]; then
        TOTAL_UPDATED=$((TOTAL_UPDATED + 1))
      else
        echo "    ⚠️  Failed to set retention — continuing."
      fi
    fi

    # Optionally delete empty groups
    if [[ "$DELETE_EMPTY" == "1" ]]; then
      set +e
      BYTES=$(aws logs describe-log-groups \
        --log-group-name-prefix "$lg" \
        --region "$r" --profile "$PROFILE" \
        --query 'logGroups[0].storedBytes' --output text 2>/dev/null)
      set -e
      BYTES=${BYTES:-0}
      if [[ "$BYTES" == "0" ]]; then
        echo "    🧹 empty group detected"
        if [[ "$DRY" != "0" ]]; then
          echo "    ↪️  would delete log group"
        else
          set +e
          aws logs delete-log-group --log-group-name "$lg" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
          D_STATUS=$?
          set -e
          if [[ $D_STATUS -eq 0 ]]; then
            TOTAL_DELETED=$((TOTAL_DELETED + 1))
            echo "    ✅ deleted"
          else
            echo "    ⚠️  Failed to delete (may have become non-empty or missing perms)."
          fi
        fi
      fi
    fi
  done

done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary across regions:\n"
printf "   • Groups seen: %d\n" "$TOTAL_GROUPS"
if [[ "$DRY" != "0" ]]; then
  echo "   • Retention updates applied: 0 (DRY_RUN)"
else
  printf "   • Retention updates applied: %d\n" "$TOTAL_UPDATED"
fi
if [[ "$DELETE_EMPTY" == "1" ]]; then
  if [[ "$DRY" != "0" ]]; then
    echo "   • Empty groups deleted: 0 (DRY_RUN)"
  else
    printf "   • Empty groups deleted: %d\n" "$TOTAL_DELETED"
  fi
fi

if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No changes performed. Re-run with DRY_RUN=0 to actually apply changes."
else
  echo "✅ Done."
fi
