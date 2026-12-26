#!/bin/sh
# Antigravity CLI (agy) 用のカスタムステータスライン
# .ccstatusline/settings.json の構成・配色を参考に、モデル / Effort / Context / Quota を表示する
# ~/.gemini/antigravity-cli/settings.json の statusLine.command から呼び出される
set -eu

LC_TIME=C jq -r '
# ANSIカラー定義 (globalBold相当で太字を付与)
def c_reset:   "\u001b[0m";
def c_blue:    "\u001b[1;94m";
def c_magenta: "\u001b[1;35m";
def c_cyan:    "\u001b[1;36m";
def c_green:   "\u001b[1;92m";
def c_bmag:    "\u001b[1;95m";
def c_yellow:  "\u001b[1;93m";
def c_gray:    "\u001b[1;90m";
def paint($color; $text): $color + $text + c_reset;

# 値を 0..100 にクランプ
def clamp_pct: if . < 0 then 0 elif . > 100 then 100 else . end;

# 小数第1位まで整形 (ロケール非依存)
def fmt1:
  ((. * 10 | round) / 10)
  | tostring
  | if contains(".") then . else . + ".0" end;

# 16文字のショートプログレスバー (ccstatusline の progress-short 相当)
def progress_bar($pct):
  (($pct | clamp_pct) * 16 / 100 | round) as $filled
  | "[" + ("█" * $filled) + ("░" * (16 - $filled)) + "]";

# ISO-8601 UTC日時をUnix秒へ変換
def parse_iso:
  if type == "string" and length > 0 then
    try (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601) catch null
  else
    null
  end;

# 相対リセット時間をコンパクト表示 (例: 3h42m, 45m, <1m)
def fmt_rel_reset($bucket):
  (
    if ($bucket.reset_in_seconds | type) == "number" then
      ($bucket.reset_in_seconds | floor)
    else
      (($bucket.reset_time | parse_iso) as $ep | if $ep then (($ep - now) | floor) else null end)
    end
  ) as $sec
  | if $sec == null then null
    elif $sec <= 0 then "now"
    elif $sec < 60 then "<1m"
    elif $sec < 3600 then "\(($sec / 60 | floor))m"
    elif $sec < 86400 then
      (($sec / 3600) | floor) as $h
      | ((($sec % 3600) / 60) | floor) as $m
      | if $m == 0 then "\($h)h" else "\($h)h\($m)m" end
    else
      (($sec / 86400) | floor) as $d
      | ((($sec % 86400) / 3600) | floor) as $h
      | if $h == 0 then "\($d)d" else "\($d)d\($h)h" end
    end;

# 絶対リセット日時をローカルタイムゾーンの曜日+時刻で表示 (例: Mon 16:50)
def fmt_abs_reset($bucket):
  (
    ($bucket.reset_time | parse_iso)
    // (if ($bucket.reset_in_seconds | type) == "number" then (now + $bucket.reset_in_seconds) else null end)
  ) as $ep
  | if $ep then ($ep | strflocaltime("%a %H:%M")) else null end;

# 有効なクォータバケット一覧を取得
def valid_buckets:
  (.quota // {})
  | if type == "object" then
      to_entries
      | map(select(
          (.value | type) == "object"
          and (.value.disabled != true)
          and ((.value.remaining_fraction | type) == "number")
        ))
    else
      []
    end;

# パターン配列の優先順で最初に一致したバケットを返す (除外パターン・除外キーを考慮)
def find_bucket($buckets; $patterns; $exclude_key; $exclude_pat):
  reduce $patterns[] as $pat (
    null;
    if . != null then .
    else
      (
        $buckets
        | map(select(
            .key != $exclude_key
            and (($exclude_pat | length) == 0 or (.key | test($exclude_pat; "i") | not))
            and (.key | test($pat; "i"))
          ))
        | first
      )
    end
  );

# 使用率 (%) を算出
def used_pct_of($bucket):
  ((1 - $bucket.remaining_fraction) * 100) | clamp_pct;

# アクティブモデルから主系統 (gemini / 3p) を判定
(.model.display_name // .model.id // "") as $raw_model
| (.model.effort // "") as $effort
| (
    if ($effort | length) > 0 then
      ($raw_model | sub(" \\((low|medium|high|xhigh|extra( high)?|max)\\)$"; ""; "i"))
    else
      $raw_model
    end
  ) as $model_name
| (
    if ((.model.id // .model.display_name // "") | test("gemini|orchestrator|^$"; "i")) then
      "gemini"
    else
      "3p"
    end
  ) as $primary
| (if $primary == "gemini" then "3p" else "gemini" end) as $secondary
| (if $primary == "gemini" then "(^|[-_])(3p|claude|gpt|anthropic|openai)([-_]|$)" else "(^|[-_])gemini([-_]|$)" end) as $other_pat
| valid_buckets as $buckets

# 主系統の 5h / weekly、および副系統の weekly バケットを解決
| find_bucket($buckets; ["^\($primary)[-_]5h$", "\($primary).*(5h|five|session)", "(5h|five|session)"]; ""; $other_pat) as $session_entry
| find_bucket($buckets; ["^\($primary)[-_]weekly$", "\($primary).*(week|7d)", "(week|7d)"]; ""; $other_pat) as $weekly_entry
| (
    if $secondary == "3p" then
      ["^3p[-_]weekly$", "(3p|claude|gpt|anthropic|openai).*(week|7d)"]
    else
      ["^gemini[-_]weekly$", "gemini.*(week|7d)"]
    end
  ) as $secondary_pats
| find_bucket($buckets; $secondary_pats; ($weekly_entry.key // ""); "") as $secondary_entry

# 各行を組み立てる
| [
    # 1行目: モデル名 + Effort
    (
      [
        (if ($model_name | length) > 0 then paint(c_blue; $model_name) else empty end),
        (if ($effort | length) > 0 then paint(c_magenta; "Effort: " + $effort) else empty end)
      ]
      | if length > 0 then join(" ") else empty end
    ),

    # 2行目: Context 使用率バー
    (
      (.context_window.used_percentage // 0 | clamp_pct) as $ctx
      | paint(c_cyan; "Context:") + " " + paint(c_cyan; progress_bar($ctx) + " " + ($ctx | fmt1) + "%")
    ),

    # 3行目: Session (5h) クォータ + リセット残時間
    (
      if $session_entry != null then
        used_pct_of($session_entry.value) as $pct
        | fmt_rel_reset($session_entry.value) as $rst
        | paint(c_green; "Session:") + " " + paint(c_green; progress_bar($pct) + " " + ($pct | round | tostring) + "%")
          + (if $rst != null then " " + paint(c_gray; "Reset:") + " " + paint(c_gray; $rst) else "" end)
      else
        empty
      end
    ),

    # 4行目: Weekly クォータ + リセット日時
    (
      if $weekly_entry != null then
        used_pct_of($weekly_entry.value) as $pct
        | fmt_abs_reset($weekly_entry.value) as $rst
        | paint(c_bmag; "Weekly: ") + " " + paint(c_bmag; progress_bar($pct) + " " + ($pct | round | tostring) + "%")
          + (if $rst != null then " " + paint(c_gray; "Reset:") + " " + paint(c_gray; $rst) else "" end)
      else
        empty
      end
    ),

    # 5行目: 副系統の Weekly クォータ (3P / Gemini)
    (
      if $secondary_entry != null then
        used_pct_of($secondary_entry.value) as $pct
        | (if $secondary == "3p" then "3P:     " else "Gemini: " end) as $label
        | paint(c_yellow; $label) + " " + paint(c_yellow; progress_bar($pct) + " " + ($pct | round | tostring) + "%")
      else
        empty
      end
    )
  ]
| join("\n")
' 2>/dev/null || true
