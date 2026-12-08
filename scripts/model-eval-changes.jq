# Compare the same metric/harness/effort across dates; touching CIs overlap.
# $base re-resolves $new against previous catalog, pool ids, and every stored model id
# (same rows and order; only the model id may differ). $prev is previous catalog plus pool ids.
# A non-empty differing base id replaces the row only when it is in $prev or is the model of an
# old row with the same key. A base id that came only from another row's stored id is ignored.
# An empty base id (including a catalog addition) keeps the new row.
def rows: split("\n") | map(select(length > 0) | split("\t")) | .[1:];
def key: [.[1], .[3], .[8], .[9], .[12]] | tojson;
($prev | split("\n") | map(select(length > 0 and (startswith("#") | not)))) as $prev_ids
| ($old | rows | group_by(key) | map({key: (.[0]|key), value: .}) | from_entries) as $before
| ($pool | split("\n") | map(select(startswith("#")|not) | split("\t") | .[2] // "")
   | map(if startswith("gpt-") then "openai" elif startswith("claude-") then "anthropic"
     elif startswith("gemini-") then "google" elif startswith("grok-") then "x-ai"
     elif startswith("muse-") then "meta" elif . == "default" then "qwen" else empty end) | unique) as $vendors
| ($old | rows | map(select(.[0] == "") | [.[1], .[12]] | tojson) | unique) as $unmapped
| ($old | rows | map(.[0]) | unique) as $models
| ($new | rows) as $new_rows
| ($base | rows) as $base_rows
| [$new_rows | to_entries | group_by(.value | key)[] | . as $group | .[]
| .key as $i | .value as $row | ($base_rows[$i] // []) as $b
| $before[$row | key] as $previous
| (if ($b[0] // "") != "" and $b[0] != $row[0]
    and (($prev_ids | index($b[0])) != null
         or (($previous // []) | any(.[0] == $b[0])))
   then $b else $row end) as $row
| $previous[0] as $prev
| if $row[0] == "" and ($vendors | index($row[2])) != null
    # variants never trigger; a model listed only as a variant is not flagged until its base id appears.
    and ($row[12] == "openrouter" and ($row[1] | test(":[A-Za-z0-9_-]+$")) | not)
    and ($unmapped | index([$row[1], $row[12]] | tojson)) == null then
    "unmapped\t" + ($row | join("\t"))
  elif $row[0] != "" and ($models | index($row[0])) == null and ($vendors | index($row[2])) != null then
    "new_model\t" + ($row | join("\t"))
  elif $prev != null and ($group|length) == 1 and ($previous|length) == 1
    and $row[10] != "true" and $prev[10] != "true" and $row[7] != "" and $prev[7] != ""
    and $row[7] != $prev[7] and $row[5] != "" and $row[6] != "" and $prev[5] != "" and $prev[6] != ""
    and (($row[5]|tonumber) > ($prev[6]|tonumber) or ($row[6]|tonumber) < ($prev[5]|tonumber)) then
      "rank_before\t" + ($prev | join("\t")), "rank_after\t" + ($row | join("\t"))
  else empty end]
# Quote one representative row per new model/name, retaining both sides of rank changes.
| unique_by(split("\t") as $r | if $r[0] == "new_model" then [$r[0], $r[1]]
    elif $r[0] == "unmapped" then [$r[0], $r[2], $r[13]] else [.] end)[]
