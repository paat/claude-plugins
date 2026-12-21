#!/usr/bin/env bash
set -euo pipefail

# Test: the citation parser extracts (paragraph, paragraph_qualifier, section,
# section_qualifier, point, point_qualifier) correctly from a handful of real
# Estonian compound references. Critical because the /laws/{act_id}/citation
# endpoint rejects the compound string and requires the parts as separate
# query params — and because superscript qualifiers (¹²³) distinguish
# different legal clauses (e.g. § 14 lg 1 vs § 14 lg 1¹ in RPS).
#
# Output is pipe-separated (non-whitespace) so empty fields survive `read -r`
# round-tripping into bash variables — tab/space would collapse adjacent
# empties under IFS whitespace rules.

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lawyer-common.sh"

check() {
  local input="$1" want="$2"
  local got
  got=$(lawyer_parse_citation "$input")
  [ "$got" = "$want" ] || { echo "FAIL: '$input' → '$got' (expected '$want')"; exit 1; }
}

# Format: "<paragraph>|<paragraph_qual>|<section>|<section_qual>|<point>|<point_qual>"
check "§ 10"                          "10|||||"
check "§ 10 lõige 1"                  "10||1|||"
check "§ 10 lõige 1 punkt 3"          "10||1||3|"
check "§ 27 lõige 4 punkt 2"          "27||4||2|"
# Narrow abbreviations and inflected Estonian forms
check "§ 3¹ lg 1 p 2"                 "3|1|1||2|"
check "§ 3¹ lg 1 p 2¹"                "3|1|1||2|1"
check "§ 3¹ lg. 1 p. 2"               "3|1|1||2|"
check "§ 3¹ lõike 1 punkti 2"         "3|1|1||2|"
# Compact numeric suffixes on selectors (backwards-compatible with prior parser)
check "§ 12 lg1 punkt3"               "12||1||3|"
check "§ 12 lõige1 punkt3"            "12||1||3|"
check "§ 3¹ lg 1 p2"                  "3|1|1||2|"
# Unicode horizontal spaces (U+00A0 NBSP, U+202F NNBSP)
check $'§\u00a012\u00a0lg\u00a01\u00a0punkt\u00a03' "12||1||3|"
check $'§\u202f12\u202flg\u202f1\u202fpunkt\u202f3' "12||1||3|"
# Optional single act name/abbreviation prefix
check "VÕS § 12 lg 1 punkt 3"         "12||1||3|"
check "TsÜS § 68 lg 1"                "68||1|||"
# ASCII fallback for 'loige' (no diacritic) — sometimes pasted that way
check "§ 5 loige 2"                   "5||2|||"
# Leading whitespace
check "  §  42   lõige  7  "          "42||7|||"
# Missing paragraph / unsupported selectors / unsafe prefixes / line breaks (fail closed — all empties)
check "lõige 1"                       "|||||"
check "§ 3¹ lg 1 p"                   "|||||"
check "§ 3¹ lg 1 p 2-4"               "|||||"
check "§ 3¹ lg 1 p 2, 3"              "|||||"
check "§ 3¹ lg 1 p 2 alapunkt 1"      "|||||"
check "§ 3¹ lg1p2"                    "|||||"
check "p 1 § 2"                       "|||||"
check "see VÕS § 12 lg 1"             "|||||"
check $'§ 12 lg 1\n§ 13'              "|||||"

# --- Superscript qualifiers (regression for issue #18) ---
# Raamatupidamise seadus § 14 lõige 1¹ — micro-entity exemption (NOT lg 1)
check "§ 14 lõige 1¹"                 "14||1|1||"
# Võlaõigusseadus § 53 lõige 4 punkt 7¹ — digital-content exception
check "§ 53 lõige 4 punkt 7¹"         "53||4||7|1"
# Paragraph itself can be superscript (§ 14¹ is a distinct paragraph)
check "§ 14¹"                         "14|1||||"
# Combined: paragraph superscript + section superscript
check "§ 14¹ lõige 2²"                "14|1|2|2||"
# Double-digit base with superscript
check "§ 100 lõige 12³"               "100||12|3||"

# Round-trip into bash vars preserves empties (regression for tab-collapse bug)
IFS='|' read -r P PQ S SQ K KQ <<< "$(lawyer_parse_citation '§ 14 lõige 1¹')"
[ "$P" = "14" ] && [ "$PQ" = "" ] && [ "$S" = "1" ] && [ "$SQ" = "1" ] \
  && [ "$K" = "" ] && [ "$KQ" = "" ] \
  || { echo "FAIL: bash read round-trip (got P=[$P] PQ=[$PQ] S=[$S] SQ=[$SQ] K=[$K] KQ=[$KQ])"; exit 1; }

echo "PASS: test-citation-parse"
