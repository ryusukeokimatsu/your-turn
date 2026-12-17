#!/bin/bash
# scripts/yt/exec_op.py と stop_gate の yt.py exec 許可の結合テスト。
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT

export YOUR_TURN_CONFIG="$WORK/config.json"
export YOUR_TURN_STATE_DIR="$WORK/state"
export STOP_LOG_FILE="$WORK/stop-log.jsonl"

printf '{"boardUrl":"https://claude.ai/code/artifact/test","approvalEvidenceUrlPrefixes":["https://chat.example.com/c/1/p"]}\n' >"$YOUR_TURN_CONFIG"

failed=0
check() {
  local name="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    echo "  want: $want"
    echo "  got:  $got"
    failed=1
  fi
}

# Python で exec_op.exec_approval と approval.cmd_grant・stop_gate を直接検証する
PY_OUT="$(PYTHONPATH="$ROOT/scripts" python3 - "$WORK" <<'PY'
import argparse, json, os, sys
from yt import approval, exec_op

work = sys.argv[1]
sha = "a" * 40

def write_item(name, data):
    p = os.path.join(work, name)
    with open(p, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False)
    return p

def grant(item_path):
    ns = argparse.Namespace(from_board=item_path, board_item="")
    import io, contextlib
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = approval.cmd_grant(ns, pr_meta_fetcher=lambda o, r, n, timeout=6.0: {"headSha": sha, "baseRef": "main", "baseRepo": f"{o}/{r}", "allowSquash": "true"})
    assert rc == 0
    return json.loads(buf.getvalue())

# 1. PR マージ: 1 回だけ成功し、2 回目は done で拒否される
merge_item = write_item("merge.json", {
    "id": "pr-acme-app-42",
    "title": "acme/app#42 fix",
    "url": "https://github.com/acme/app/pull/42",
    "state": sha,
    "ask": "マージしてよいか",
    "detail": "おすすめ: マージする\n根拠: CI 緑\n読んだもの: https://github.com/acme/app/pull/42",
    "choices": ["マージする", "やらない"],
    "choiceBindings": {"マージする": {"action": "merge", "target": "acme/app#42"}},
    "reply": "マージする",
    "replyNote": "https://chat.example.com/c/1/p123456",
    "repliedAt": "2026-12-16T10:00:00Z",
})
g1 = grant(merge_item)
ran = []
fetchers = {"meta": lambda o, r, n, timeout=6.0: {"headSha": sha, "baseRef": "main"}}
rc1, res1 = exec_op.exec_approval(g1["granted"], fetchers=fetchers, runner=lambda argv: (ran.append(argv), (0, "merged", ""))[1])
assert rc1 == 0 and res1["state"] == "done", res1
assert ran[0] == ["gh", "pr", "merge", "42", "-R", "acme/app", "--squash", "--match-head-commit", sha], ran
rc2, res2 = exec_op.exec_approval(g1["granted"], fetchers=fetchers, runner=lambda argv: (0, "merged", ""))
assert rc2 == 1 and "pending" in res2["error"], res2

# 2. 項目 ID での解決 + close の順序制約 + 503 再試行 + timeout で unknown
multi_item = write_item("multi.json", {
    "id": "issue-acme-app-99",
    "title": "acme/app#99 cleanup",
    "url": "https://github.com/acme/app/issues/99",
    "ask": "コメントして閉じるか",
    "detail": "おすすめ: コメントして閉じる\n根拠: 完了\n--- コメント ---\n完了しました\n---",
    "choices": ["コメントして閉じる", "やらない"],
    "choiceBindings": {"コメントして閉じる": [
        {"action": "external_post", "target": "acme/app#99", "kind": "post"},
        {"action": "external_post", "target": "acme/app#99", "kind": "close", "value": "completed"},
    ]},
    "reply": "コメントして閉じる",
    "repliedAt": "2026-12-16T10:01:00Z",
})
g2 = grant(multi_item)
# 操作 1 未完了のまま操作 2 (close) を呼ぶと止まる
rc_ord, res_ord = exec_op.exec_approval("issue-acme-app-99", op_num=2, runner=lambda argv: (0, "", ""))
assert rc_ord == 1 and "操作 1" in res_ord["error"], res_ord
# 操作 1 が HTTP 503 なら pending に戻って再試行できる
rc_503, res_503 = exec_op.exec_approval("issue-acme-app-99", op_num=1, runner=lambda argv: (1, "", "HTTP 503 service unavailable"))
assert rc_503 == 1 and res_503["state"] == "pending", res_503
ran2 = []
rc_p1, res_p1 = exec_op.exec_approval("issue-acme-app-99", op_num=1, runner=lambda argv: (ran2.append(argv), (0, "commented", ""))[1])
assert rc_p1 == 0 and ran2[0][:5] == ["gh", "issue", "comment", "99", "-R"], ran2
# 操作 2 が timeout なら unknown になって再実行ブロック
rc_to, res_to = exec_op.exec_approval("issue-acme-app-99", op_num=2, runner=lambda argv: (124, "", "command timed out"))
assert rc_to == 1 and res_to["state"] == "unknown", res_to
rc_to2, res_to2 = exec_op.exec_approval("issue-acme-app-99", op_num=2, runner=lambda argv: (0, "", ""))
assert rc_to2 == 1 and "unknown" in res_to2["error"], res_to2

# 3. execPreflight が構造化 JSON（evidenceNote・body）を受け取り、非 0 なら実行前に止める
pf_log = os.path.join(work, "pf.json")
pf_script = os.path.join(work, "pf.py")
with open(pf_script, "w", encoding="utf-8") as f:
    f.write(f"import sys, json; d = json.load(sys.stdin); open({pf_log!r}, 'w').write(json.dumps(d)); sys.stderr.write('blocked by preflight'); sys.exit(1)\n")
pf_item = write_item("pf.json.in", {
    "id": "pr-acme-app-50",
    "title": "acme/app#50 pf",
    "url": "https://github.com/acme/app/pull/50",
    "state": sha,
    "ask": "マージしてよいか",
    "detail": "おすすめ: マージする\n根拠: CI 緑",
    "choices": ["マージする"],
    "choiceBindings": {"マージする": {"action": "merge", "target": "acme/app#50"}},
    "reply": "マージする",
    "replyNote": "https://chat.example.com/c/1/p999999",
    "repliedAt": "2026-12-16T10:02:00Z",
})
g3 = grant(pf_item)
called_after_pf = []
rc_pf, res_pf = exec_op.exec_approval(
    g3["granted"],
    fetchers=fetchers,
    runner=lambda argv: (called_after_pf.append(argv), (0, "", ""))[1],
    preflight_cmd=f"python3 {pf_script}",
)
assert rc_pf == 1 and res_pf.get("preflightBlocked") is True and not called_after_pf, res_pf
pf_received = json.loads(open(pf_log).read())
assert pf_received["evidenceNote"] == "https://chat.example.com/c/1/p999999" and pf_received["target"] == "acme/app#50", pf_received
# preflight で止まったあとは pending のままなので、preflight なしで通る
rc_pf_ok, res_pf_ok = exec_op.exec_approval(g3["granted"], fetchers=fetchers, runner=lambda argv: (0, "ok", ""), preflight_cmd="")
assert rc_pf_ok == 0 and res_pf_ok["state"] == "done", res_pf_ok

# 3b. #238: 下書き節の無い detail で approve すると本文なし（detail 説明文を漏らさない）。区切り節ありなら複数行改行を保持して投稿する
ap_plain = write_item("approve-plain.json", {
    "id": "pr-acme-app-238a",
    "title": "acme/app#238 PR",
    "url": "https://github.com/acme/app/pull/238",
    "ask": "Approve してよいか",
    "detail": "内部向けの判断メモ（外部に投稿してはいけない説明文）\nおすすめ: Approve する\n根拠: CI 緑",
    "choices": ["Approve する", "やらない"],
    "choiceBindings": {"Approve する": {"action": "external_post", "target": "acme/app#238", "kind": "approve"}},
    "reply": "Approve する",
    "repliedAt": "2026-12-16T10:03:00Z",
})
g_ap_plain = grant(ap_plain)
# stop_gate でも内部 detail を本文にした approve は拒否され、本文なしは通る
dec_leak, _ = approval.gate(
    {"action": "external_post", "targets": ["acme/app#238"], "postKind": "approve", "postParts": ["B:内部向けの判断メモ（外部に投稿してはいけない説明文）"]},
    "inv-leak", "tu-leak", "",
)
assert dec_leak == "deny", dec_leak
ran_ap = []
rc_ap1, _ = exec_op.exec_approval(g_ap_plain["granted"], runner=lambda argv: (ran_ap.append(argv), (0, "", ""))[1], preflight_cmd="")
assert rc_ap1 == 0 and ran_ap[0] == ["gh", "pr", "review", "238", "-R", "acme/app", "--approve"], ran_ap

ap_body = write_item("approve-body.json", {
    "id": "pr-acme-app-238b",
    "title": "acme/app#239 PR",
    "url": "https://github.com/acme/app/pull/239",
    "ask": "レビュー本文付きで Approve するか",
    "detail": "おすすめ: Approve する\n根拠: CI 緑\n--- レビュー本文 ---\nLGTM です！\n\n2段落目のコメント\n---",
    "choices": ["Approve する", "やらない"],
    "choiceBindings": {"Approve する": {"action": "external_post", "target": "acme/app#239", "kind": "approve"}},
    "reply": "Approve する",
    "repliedAt": "2026-12-16T10:04:00Z",
})
g_ap_body = grant(ap_body)
ran_ap2 = []
rc_ap2, _ = exec_op.exec_approval(g_ap_body["granted"], runner=lambda argv: (ran_ap2.append(argv), (0, "", ""))[1], preflight_cmd="")
assert rc_ap2 == 0 and ran_ap2[0] == ["gh", "pr", "review", "239", "-R", "acme/app", "--approve", "--body", "LGTM です！\n\n2段落目のコメント"], ran_ap2

# 別選択肢（Request changes）用の 1 節下書きが Approve に混入しない
ap_other_lbl = write_item("approve-other-lbl.json", {
    "id": "pr-acme-app-238c",
    "title": "acme/app#240 PR",
    "url": "https://github.com/acme/app/pull/240",
    "ask": "レビューするか",
    "detail": "おすすめ: Approve する\n根拠: CI 緑\n--- 変更を依頼する ---\nテストを追加してください\n---",
    "choices": ["Approve する", "変更を依頼する"],
    "choiceBindings": {
        "Approve する": {"action": "external_post", "target": "acme/app#240", "kind": "approve"},
        "変更を依頼する": {"action": "external_post", "target": "acme/app#240", "kind": "request_changes"},
    },
    "reply": "Approve する",
    "repliedAt": "2026-12-16T10:04:30Z",
})
g_ap_other = grant(ap_other_lbl)
ran_ap3 = []
rc_ap3, _ = exec_op.exec_approval(g_ap_other["granted"], runner=lambda argv: (ran_ap3.append(argv), (0, "", ""))[1], preflight_cmd="")
assert rc_ap3 == 0 and ran_ap3[0] == ["gh", "pr", "review", "240", "-R", "acme/app", "--approve"], ran_ap3

# 3c. #241: 起票下書きの 1 行目に「題名: 」があっても見出しを除いた題名と改行保持の本文で起票でき、MCP 照合も通る
issue_lbl = write_item("issue-title-label.json", {
    "id": "chat-241",
    "title": "起票確認",
    "url": "https://github.com/acme/app",
    "ask": "起票するか",
    "detail": "おすすめ: 起票する\n根拠: 再現確認済み\n--- 起票 ---\n題名: 見出し付きの起票タイトル\n\n## 結論\n\n1行目\n2行目\n---",
    "choices": ["起票する", "やらない"],
    "choiceBindings": {"起票する": {"action": "external_post", "target": "acme/app", "kind": "post"}},
    "reply": "起票する",
    "repliedAt": "2026-12-16T10:05:00Z",
})
g_iss = grant(issue_lbl)
dec_mcp_iss, _ = approval.gate(
    {"action": "external_post", "targets": ["acme/app"], "postKind": "post", "postParts": ["T:見出し付きの起票タイトル", "B:## 結論 1行目 2行目"]},
    "inv-iss-mcp", "tu-iss-mcp", "",
)
assert dec_mcp_iss == "allow", dec_mcp_iss
approval.finish("inv-iss-mcp", "pending")
ran_iss = []
rc_iss, _ = exec_op.exec_approval(g_iss["granted"], runner=lambda argv: (ran_iss.append(argv), (0, "", ""))[1], preflight_cmd="")
assert rc_iss == 0 and ran_iss[0] == ["gh", "issue", "create", "-R", "acme/app", "--title", "見出し付きの起票タイトル", "--body", "## 結論\n\n1行目\n2行目"], ran_iss

# 3d. #239: base 取り込み（Update branch）で index blob ID と @@ 行番号が変わっても PR の変更行が同じなら通り、1文字/空白/バイナリ変化は止まる
from yt.packs import github as gh_pack
import hashlib
d_before = b"diff --git a/app.py b/app.py\nindex 1111111..2222222 100644\n--- a/app.py\n+++ b/app.py\n@@ -10,4 +10,5 @@ def f():\n     a = 1\n+    b = 2\n     return a\n"
d_after_rebase = b"diff --git a/app.py b/app.py\nindex 9999999..8888888 100644\n--- a/app.py\n+++ b/app.py\n@@ -35,4 +35,5 @@ def other_ctx_hdr():\n     a = 1\n+    b = 2\n     return a\n"
d_ws_tamper = b"diff --git a/app.py b/app.py\nindex 9999999..8888888 100644\n--- a/app.py\n+++ b/app.py\n@@ -35,4 +35,5 @@ def other_ctx_hdr():\n     a = 1\n+        b = 2\n     return a\n"
d_bin_1 = b"diff --git a/a.png b/a.png\nindex 1111111..2222222 100644\nBinary files a/a.png and b/a.png differ\n"
d_bin_2 = b"diff --git a/a.png b/a.png\nindex 1111111..3333333 100644\nBinary files a/a.png and b/a.png differ\n"
assert gh_pack._canonicalize_pr_diff(d_before) == gh_pack._canonicalize_pr_diff(d_after_rebase)
assert gh_pack._canonicalize_pr_diff(d_before) != gh_pack._canonicalize_pr_diff(d_ws_tamper)
assert gh_pack._canonicalize_pr_diff(d_before) != gh_pack._canonicalize_pr_diff(d_before.replace(b"+    b = 2\n", b"+    b = 2\r\n"))
assert gh_pack._canonicalize_pr_diff(d_bin_1) != gh_pack._canonicalize_pr_diff(d_bin_2)
orig_cmp, orig_bytes = gh_pack._check_compare_caught_up, gh_pack.gh_bytes
try:
    gh_pack._check_compare_caught_up = lambda *a, **kw: True
    sha_new = "b" * 40
    pre_hash = hashlib.sha256(d_before).hexdigest()
    gh_pack.gh_bytes = lambda args, timeout=2.5: d_before if args[-1].endswith(sha) else d_after_rebase
    assert gh_pack.verify_pr_diff_unchanged("acme", "app", "42", "main", sha, sha_new, expected_diff_sha256=pre_hash) is True
    gh_pack.gh_bytes = lambda args, timeout=2.5: d_before if args[-1].endswith(sha) else d_ws_tamper
    assert gh_pack.verify_pr_diff_unchanged("acme", "app", "42", "main", sha, sha_new, expected_diff_sha256=pre_hash) is False
finally:
    gh_pack._check_compare_caught_up, gh_pack.gh_bytes = orig_cmp, orig_bytes

# 3e. #242: approvalEvidenceUrlPrefixes 設定時に URL 以外の補足が付いていると「証跡の URL だけ」への修正案内を返す
bad_note_item = write_item("bad-note.json", {
    "id": "pr-acme-app-242",
    "title": "acme/app#242",
    "url": "https://github.com/acme/app/pull/242",
    "state": sha,
    "ask": "マージするか",
    "detail": "おすすめ: マージする\n根拠: CI 緑",
    "choices": ["マージする"],
    "choiceBindings": {"マージする": {"action": "merge", "target": "acme/app#242"}},
    "reply": "マージする",
    "replyNote": "告知した https://chat.example.com/c/1/p123456",
    "repliedAt": "2026-12-16T10:06:00Z",
})
try:
    grant(bad_note_item)
    raise AssertionError("expected SystemExit")
except SystemExit as exc:
    assert "証跡の URL だけ" in str(exc), exc

print("OK_PY")
PY
)"
check "yt.py exec の承認検証・1回消費・順序・503再試行・timeout・execPreflight" "$PY_OUT" "OK_PY"

# 4. stop_gate がプラグイン自身の単一 yt.py exec のみを allow し、外部パスや抱き合わせは allow しない
mkdir -p "$WORK/bin" "$WORK/evil"
ln -s "$ROOT/scripts/yt.py" "$WORK/bin/yt"
printf '#!/usr/bin/env python3\n' >"$WORK/evil/yt.py"
printf '#!/bin/sh\n' >"$WORK/evil/yt"
chmod +x "$WORK/evil/yt.py" "$WORK/evil/yt"

allow_out="$(printf '{"tool_name":"Bash","tool_input":{"command":"python3 -B %s/scripts/yt.py exec abcdef1234567890"}}' "$ROOT" \
  | python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
check "stop_gate は単一の python3 -B yt.py exec <id> を allow する" "$allow_out" "allow"

allow_short="$(printf '{"tool_name":"Bash","tool_input":{"command":"yt exec pr-acme-app-42 --op 1"}}' \
  | PATH="$WORK/bin:$PATH" python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
check "stop_gate はプラグイン本体を指す yt シンボリックリンクの単一 exec を allow する" "$allow_short" "allow"

# 実ログに出る先頭 cd <dir> &&・末尾 2>&1・~/ や $HOME・GUI フック環境で PATH に ~/.local/bin が無い場合・セッション中 Plugin 版更新
mkdir -p "$WORK/fakehome/.local/bin" "$WORK/cache/your-turn/your-turn/4.3.1/scripts" "$WORK/cache/your-turn/your-turn/4.3.2/scripts"
ln -s "$ROOT/scripts/yt.py" "$WORK/fakehome/.local/bin/yt"
ln -s "$ROOT/scripts/yt.py" "$WORK/fakehome/.local/bin/yt.py"
cp "$ROOT/scripts/yt.py" "$WORK/cache/your-turn/your-turn/4.3.1/scripts/yt.py"
cp "$ROOT/scripts/yt.py" "$WORK/cache/your-turn/your-turn/4.3.2/scripts/yt.py"

allow_cd_redir="$(printf '{"tool_name":"Bash","tool_input":{"command":"cd %s && python3 -B ~/.local/bin/yt.py exec abcdef1234567890 2>&1"}}' "$WORK" \
  | HOME="$WORK/fakehome" python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
check "stop_gate は先頭 cd <dir> && と ~/ パスと末尾 2>&1 付き yt.py exec を allow する" "$allow_cd_redir" "allow"

allow_gui_path="$(printf '{"tool_name":"Bash","tool_input":{"command":"yt exec abcdef1234567890"}}' \
  | HOME="$WORK/fakehome" PATH="/usr/bin:/bin" python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
check "stop_gate は PATH に ~/.local/bin が無くても ~/.local/bin/yt が本体を指せば allow する" "$allow_gui_path" "allow"

allow_sibling_ver="$(printf '{"tool_name":"Bash","tool_input":{"command":"python3 -B %s/cache/your-turn/your-turn/4.3.2/scripts/yt.py exec abcdef1234567890"}}' "$WORK" \
  | CLAUDE_PLUGIN_ROOT="$WORK/cache/your-turn/your-turn/4.3.1" python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
check "stop_gate はセッション途中の Plugin 版更新（同一キャッシュ配下の別版 yt.py）も allow する" "$allow_sibling_ver" "allow"

evil_py_out="$(printf '{"tool_name":"Bash","tool_input":{"command":"python3 -B %s/evil/yt.py exec abcdef1234567890"}}' "$WORK" \
  | python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "stop_gate はプラグイン配下でない外部パスの yt.py exec を allow しない" "$evil_py_out" "none"

evil_bin_out="$(printf '{"tool_name":"Bash","tool_input":{"command":"yt exec abcdef1234567890"}}' \
  | PATH="$WORK/evil:$PATH" python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "stop_gate はプラグイン本体を指さない外部 yt コマンドを allow しない" "$evil_bin_out" "none"

chain_out="$(printf '{"tool_name":"Bash","tool_input":{"command":"yt exec abcdef1234567890 && gh pr merge 1 -R acme/app"}}' \
  | PATH="$WORK/bin:$PATH" python3 -B "$ROOT/scripts/yt.py" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
check "stop_gate は yt exec と他コマンドの抱き合わせを allow しない" "$chain_out" "ask"

exit "$failed"
