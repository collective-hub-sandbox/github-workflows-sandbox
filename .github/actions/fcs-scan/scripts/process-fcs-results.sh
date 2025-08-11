#!/bin/bash
set -euo pipefail

# Script to process CrowdStrike FCS scan results and generate a markdown report
# Usage: process-fcs-results.sh [results-file] [output-file]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Function to show usage
usage() {
  echo "Usage: $0 [results-file] [output-file]"
  echo "  results-file: Path to FCS JSON results file (default: results.json)"
  echo "  output-file: Path to output markdown file (default: scan-report.md)"
  echo ""
  echo "Example:"
  echo "  $0 results.json comment.md"
  exit 0
}

# Check for help flag
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
fi

# Default values
RESULTS_FILE="${1:-results.json}"
OUTPUT_FILE="${2:-scan-report.md}"

# Function to get severity emoji
get_severity_emoji() {
  local severity="$1"
  case "$severity" in
  "critical") echo "🔴" ;;
  "high") echo "🟠" ;;
  "medium") echo "🟡" ;;
  "low") echo "🔵" ;;
  "info") echo "ℹ️" ;;
  *) echo "⚪" ;;
  esac
}

# Function to capitalize first letter
capitalize() {
  echo "$(tr '[:lower:]' '[:upper:]' <<<"${1:0:1}")${1:1}"
}

# Check if jq is available
if ! command -v jq &>/dev/null; then
  echo "Error: jq is required but not installed"
  exit 1
fi

# Check if results file exists
if [[ ! -f "$RESULTS_FILE" ]]; then
  echo "Warning: Results file '$RESULTS_FILE' not found"
  echo "Creating minimal report..."

  cat >"$OUTPUT_FILE" <<'EOF'
## 🛡️ CrowdStrike FCS Terraform Security Scan Results

⚠️ **Scan results file not found**

The security scan may have failed or not produced results. Please check the workflow logs for more details.

---
*🤖 This scan was performed by [CrowdStrike Falcon Cloud Security](https://github.com/CrowdStrike/fcs-action)*
EOF
  exit 0
fi

echo "Processing FCS results from '$RESULTS_FILE'..."

# Parse JSON and extract key information
SCAN_DATA=$(cat "$RESULTS_FILE")

# Check if the JSON is valid
if ! echo "$SCAN_DATA" | jq empty 2>/dev/null; then
  echo "Error: Invalid JSON in results file"
  exit 1
fi

# Extract summary information from FCS format
CRITICAL_COUNT=$(echo "$SCAN_DATA" | jq -r '.detection_summary.critical // 0')
HIGH_COUNT=$(echo "$SCAN_DATA" | jq -r '.detection_summary.high // 0')
MEDIUM_COUNT=$(echo "$SCAN_DATA" | jq -r '.detection_summary.medium // 0')
LOW_COUNT=$(echo "$SCAN_DATA" | jq -r '.detection_summary.low // 0')
INFO_COUNT=$(echo "$SCAN_DATA" | jq -r '.detection_summary.info // 0')
TOTAL_ISSUES=$(echo "$SCAN_DATA" | jq -r '.detection_summary.total // 0')

# Extract rule detections (FCS format uses rule_detections in newer versions)
RULE_DETECTIONS=$(echo "$SCAN_DATA" | jq -r '.rule_detections // .policy_detections // []')

# Start generating markdown report
{
  echo "## 🛡️ CrowdStrike FCS Terraform Security Scan Results"
  echo ""

  if [[ $TOTAL_ISSUES -eq 0 ]]; then
    echo "✅ **No security issues found!**"
    echo ""
    echo "All Terraform files passed the security scan without any detected misconfigurations."
  else
    echo "⚠️ **Found $TOTAL_ISSUES potential security issue(s)**"
    echo ""
    echo "| Severity | Count |"
    echo "|----------|-------|"

    if [[ $CRITICAL_COUNT -gt 0 ]]; then
      echo "| $(get_severity_emoji "critical") Critical | $CRITICAL_COUNT |"
    fi
    if [[ $HIGH_COUNT -gt 0 ]]; then
      echo "| $(get_severity_emoji "high") High | $HIGH_COUNT |"
    fi
    if [[ $MEDIUM_COUNT -gt 0 ]]; then
      echo "| $(get_severity_emoji "medium") Medium | $MEDIUM_COUNT |"
    fi
    if [[ $LOW_COUNT -gt 0 ]]; then
      echo "| $(get_severity_emoji "low") Low | $LOW_COUNT |"
    fi
    if [[ $INFO_COUNT -gt 0 ]]; then
      echo "| $(get_severity_emoji "info") Info | $INFO_COUNT |"
    fi
    echo ""

    # Add a summary of critical and high severity issues for quick visibility
    if [[ $CRITICAL_COUNT -gt 0 || $HIGH_COUNT -gt 0 ]]; then
      echo "### ⚠️ Priority Issues"
      echo ""
      if [[ $CRITICAL_COUNT -gt 0 ]]; then
        echo "🔴 **$CRITICAL_COUNT Critical** severity issues require immediate attention"
      fi
      if [[ $HIGH_COUNT -gt 0 ]]; then
        echo "🟠 **$HIGH_COUNT High** severity issues should be addressed soon"
      fi
      echo ""
    fi

    # Process detailed findings from FCS format
    if echo "$RULE_DETECTIONS" | jq -e '. | length > 0' >/dev/null 2>&1; then
      echo "### 📋 Detailed Findings"
      echo ""
      echo "<details>"
      echo "<summary><strong>🔍 Click to expand detailed findings</strong> (${TOTAL_ISSUES} issues found)</summary>"
      echo ""

      # Process rule detections by severity (handle both "High"/"HIGH" formats)
      for severity in "critical" "high" "medium" "low"; do
        severity_upper=$(echo "$severity" | tr '[:lower:]' '[:upper:]')
        severity_title=$(capitalize "$severity")

        # Try both formats: "High" and "HIGH", and fallback compatibility
        severity_rules=$(echo "$RULE_DETECTIONS" | jq --arg sev1 "$severity_title" --arg sev2 "$severity_upper" '[.[] | select(.severity == $sev1 or .severity == $sev2)]')
        rule_count=$(echo "$severity_rules" | jq 'length')

        if [[ $rule_count -gt 0 ]]; then
          echo "#### $(get_severity_emoji "$severity") $(capitalize "$severity") Severity Issues"
          echo ""

          # Show up to 10 rules per severity
          echo "$severity_rules" | jq -r '.[0:10][] | 
            "**🔎 " + (.rule_name // .policy_name // "Unknown Rule") + "**\n" +
            "- **Category:** " + (.rule_category // .policy_category // "Unknown") + "  \n" +
            (if .service then "- **Service:** " + .service + "  \n" else "" end) +
            "- **Description:** " + (.description // "No description available") + "  \n" +
            "- **Detections:** " + (.detections | length | tostring) + " issue(s)  \n" +
            (.detections[0:3] | map(
              "  - **File:** `" + (.file // "unknown") + "`" +
              (if .line then " (Line " + (.line | tostring) + ")" else "" end) + "  " +
              (if .resource_name then "\n    **Resource:** `" + .resource_name + "`" else "" end) + "  " +
              (if .reason then "\n    **Issue:** " + .reason else "" end) + "  " +
              (if .recommendation then "\n    **Fix:** " + .recommendation else "" end) + "  " +
              (if .remediation then "\n    **Remediation:** `" + .remediation + "`" else "" end) + "  "
            ) | join("\n\n")) +
            (if (.detections | length) > 3 then 
              "\n<details>\n<summary>  - <em>... and " + ((.detections | length) - 3 | tostring) + " more detection(s) in this rule (click to expand)</em></summary>\n\n" +
              (.detections[3:] | map(
                "  - **File:** `" + (.file // "unknown") + "`" +
                (if .line then " (Line " + (.line | tostring) + ")" else "" end) + "  " +
                (if .resource_name then "\n    **Resource:** `" + .resource_name + "`" else "" end) + "  " +
                (if .reason then "\n    **Issue:** " + .reason else "" end) + "  " +
                (if .recommendation then "\n    **Fix:** " + .recommendation else "" end) + "  " +
                (if .remediation then "\n    **Remediation:** `" + .remediation + "`" else "" end) + "  "
              ) | join("\n\n")) +
              "\n</details>"
            else "" end) +
            "\n"'

          if [[ $rule_count -gt 10 ]]; then
            remaining=$((rule_count - 10))
            echo "*... and $remaining more $severity severity rules*"
            echo ""
          fi
        fi
      done

      # Add scan metadata if available
      scan_timestamp=$(echo "$SCAN_DATA" | jq -r '.scan_performed_at // empty')
      if [[ -n "$scan_timestamp" ]]; then
        echo "### 📊 Scan Details"
        echo ""
        echo "- **Scan Time:** $scan_timestamp"

        files_scanned=$(echo "$SCAN_DATA" | jq -r '.stats.files_stats.total // empty')
        if [[ -n "$files_scanned" ]]; then
          echo "- **Files Scanned:** $files_scanned"
        fi

        rules_total=$(echo "$SCAN_DATA" | jq -r '.stats.rule_stats.total_rules // empty')
        if [[ -n "$rules_total" ]]; then
          echo "- **Total Rules:** $rules_total"
        fi

        scan_duration=$(echo "$SCAN_DATA" | jq -r '.scan_duration_seconds // empty')
        if [[ -n "$scan_duration" ]]; then
          echo "- **Scan Duration:** ${scan_duration}s"
        fi

        fcs_version=$(echo "$SCAN_DATA" | jq -r '.fcs_version // empty')
        if [[ -n "$fcs_version" ]]; then
          echo "- **FCS Version:** $fcs_version"
        fi
        echo ""
      fi

      echo "</details>"
      echo ""
    fi
  fi

  echo "---"
  echo "*🤖 This scan was performed by [CrowdStrike Falcon Cloud Security](https://github.com/CrowdStrike/fcs-action)*"
  echo ""
  echo "<!-- CrowdStrike FCS Terraform Security Scan Results -->"

} >"$OUTPUT_FILE"

echo "✅ Markdown report generated: $OUTPUT_FILE"

# Output summary to stdout for logging
echo ""
echo "=== SCAN SUMMARY ==="
echo "Total Issues: $TOTAL_ISSUES"
echo "Critical: $CRITICAL_COUNT, High: $HIGH_COUNT, Medium: $MEDIUM_COUNT, Low: $LOW_COUNT, Info: $INFO_COUNT"

# Set exit code based on severity
if [[ $CRITICAL_COUNT -gt 0 ]]; then
  echo "❌ Critical issues found - failing build"
  exit 2
elif [[ $HIGH_COUNT -gt 0 ]]; then
  echo "⚠️ High severity issues found - review recommended"
  exit 1
else
  echo "✅ No critical or high severity issues found"
  exit 0
fi
