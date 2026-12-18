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
    "replies": [
        {"repliedAt": "2026-12-16T09:50:00Z", "reply": "マージする", "replyNote": "https://chat.example.com/c/1/p888888", "state": sha},
        {"repliedAt": "2026-12-16T10:02:00Z", "reply": "マージする", "replyNote": "https://chat.example.com/c/1/p999999", "state": sha},
    ],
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
assert pf_received["priorEvidenceNotes"] == ["https://chat.example.com/c/1/p888888"] and len(pf_received["ops"]) == 1, pf_received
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
# stop_gate でも別 kind（request_changes）は拒否され、exec_op は内部 detail を漏らさず本文なしで approve する
dec_rc_mismatch, _ = approval.gate(
    {"action": "external_post", "targets": ["acme/app#238"], "postKind": "request_changes", "postParts": []},
    "inv-rc-mis", "tu-rc-mis", "",
)
assert dec_rc_mismatch == "deny", dec_rc_mismatch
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

# 3d. #261: マージ先 baseRef または現在の headSha が承認時点（state）から変わっていれば拒否し、一致するときだけ承認された headSha でマージする
sha_new = "b" * 40
upd_merge = write_item("upd-merge.json", {
    "id": "pr-acme-app-246",
    "title": "acme/app#246",
    "url": "https://github.com/acme/app/pull/246",
    "state": f"{sha}:main:ready",
    "baseRefName": "main",
    "ask": "マージするか",
    "detail": "おすすめ: マージする\n根拠: CI 緑",
    "choices": ["マージする"],
    "choiceBindings": {"マージする": {"action": "merge", "target": "acme/app#246"}},
    "reply": "マージする",
    "replyNote": "告知した https://chat.example.com/c/1/p123456",
    "repliedAt": "2026-12-16T10:06:00Z",
})
g_upd = grant(upd_merge)
assert g_upd.get("replyNote") == "告知した https://chat.example.com/c/1/p123456", g_upd
rc_base_chg, res_base_chg = exec_op.exec_approval(
    g_upd["granted"],
    fetchers={"meta": lambda o, r, n, timeout=6.0: {"headSha": sha, "baseRef": "release"}},
    runner=lambda argv: (0, "", ""),
    preflight_cmd="",
)
assert rc_base_chg == 1 and "マージ先" in res_base_chg["error"], res_base_chg
rc_head_chg, res_head_chg = exec_op.exec_approval(
    g_upd["granted"],
    fetchers={"meta": lambda o, r, n, timeout=6.0: {"headSha": sha_new, "baseRef": "main"}, "diff_ok": lambda *a, **kw: False, "ci": lambda *a, **kw: True},
    runner=lambda argv: (0, "", ""),
    preflight_cmd="",
)
assert rc_head_chg == 1 and "変わっています" in res_head_chg["error"], res_head_chg
rc_ci_pend, res_ci_pend = exec_op.exec_approval(
    g_upd["granted"],
    fetchers={"meta": lambda o, r, n, timeout=6.0: {"headSha": sha_new, "baseRef": "main"}, "diff_ok": lambda *a, **kw: True, "ci": lambda *a, **kw: False},
    runner=lambda argv: (0, "", ""),
    preflight_cmd="",
)
assert rc_ci_pend == 1 and "CI" in res_ci_pend["error"], res_ci_pend
ran_upd = []
rc_upd_ok, res_upd_ok = exec_op.exec_approval(
    g_upd["granted"],
    fetchers={"meta": lambda o, r, n, timeout=6.0: {"headSha": sha_new, "baseRef": "main"}, "diff_ok": lambda *a, **kw: True, "ci": lambda *a, **kw: True},
    runner=lambda argv: (ran_upd.append(argv), (0, "merged", ""))[1],
    preflight_cmd="",
)
assert rc_upd_ok == 0 and ran_upd[0][-2:] == ["--match-head-commit", sha_new], (res_upd_ok, ran_upd)

# 3e. #245: deploy（gh-release:owner/repo:edit:<tag>）は isDraft=True かつ tagName 一致のときだけ --draft=false で公開する
rel_item = write_item("rel-245.json", {
    "id": "rel-acme-app-v440",
    "title": "Release v4.4.0",
    "url": "https://github.com/acme/app/releases/tag/v4.4.0",
    "ask": "下書きを公開するか",
    "detail": "おすすめ: 公開する\n根拠: CI 緑",
    "choices": ["公開する", "やらない"],
    "choiceBindings": {"公開する": {"action": "deploy", "target": "gh-release:acme/app:edit:v4.4.0"}},
    "reply": "公開する",
    "repliedAt": "2026-12-16T10:07:00Z",
})
g_rel = grant(rel_item)
rc_not_draft, res_not_draft = exec_op.exec_approval(
    g_rel["granted"],
    fetchers={"release": lambda o, r, t, timeout=6.0: {"tagName": "v4.4.0", "isDraft": False}},
    runner=lambda argv: (0, "", ""),
    preflight_cmd="",
)
assert rc_not_draft == 1 and "draft" in res_not_draft["error"], res_not_draft
ran_rel = []
rc_rel_ok, res_rel_ok = exec_op.exec_approval(
    g_rel["granted"],
    fetchers={"release": lambda o, r, t, timeout=6.0: {"tagName": "v4.4.0", "isDraft": True}},
    runner=lambda argv: (ran_rel.append(argv), (0, "published", ""))[1],
    preflight_cmd="",
)
assert rc_rel_ok == 0 and ran_rel[0] == ["gh", "release", "edit", "v4.4.0", "-R", "acme/app", "--draft=false"], (res_rel_ok, ran_rel)

# 3f. Codex レビュー回帰: (1) deploy:gh-release:create で区切り節の無い detail 内部メモを --notes に漏らさず --generate-notes にする、(2) state の <SHA>:<base>:ready だけでも grant 時に baseRef 不一致を検出する
rel_create_item = write_item("rel-create.json", {
    "id": "rel-acme-app-create",
    "title": "Release v4.4.1",
    "url": "https://github.com/acme/app/releases/tag/v4.4.1",
    "ask": "作成するか",
    "detail": "内部メモ（公開してはいけない判断根拠）\nおすすめ: 作成する\n根拠: CI 緑",
    "choices": ["作成する"],
    "choiceBindings": {"作成する": {"action": "deploy", "target": "gh-release:acme/app:create:v4.4.1"}},
    "reply": "作成する",
    "repliedAt": "2026-12-16T10:08:00Z",
})
g_rel_c = grant(rel_create_item)
rc_rc, res_rc = exec_op.exec_approval(g_rel_c["granted"], dry_run=True, preflight_cmd="")
assert rc_rc == 0 and "--generate-notes" in res_rc["argv"] and "--notes" not in res_rc["argv"], res_rc

state_only_base = write_item("state-base.json", {
    "id": "pr-acme-app-247",
    "title": "acme/app#247",
    "url": "https://github.com/acme/app/pull/247",
    "state": f"{sha}:main:ready",
    "ask": "マージするか",
    "detail": "おすすめ: マージする\n根拠: CI 緑",
    "choices": ["マージする"],
    "choiceBindings": {"マージする": {"action": "merge", "target": "acme/app#247"}},
    "reply": "マージする",
    "repliedAt": "2026-12-16T10:09:00Z",
})
try:
    ns_sb = argparse.Namespace(from_board=state_only_base, board_item="")
    approval.cmd_grant(ns_sb, pr_meta_fetcher=lambda o, r, n, timeout=6.0: {"headSha": sha, "baseRef": "release", "baseRepo": f"{o}/{r}"})
    raise AssertionError("expected base mismatch failure from state")
except SystemExit as exc:
    assert "マージ先" in str(exc), exc

# 3g. #248: detail の区切り見出し（--- ...）に他の選択肢名が含まれるのに投稿を行う選択肢の見出し節が無い場合は validate_item_choice_bindings_scope と cmd_grant の両方で拒否する
bad_248 = {
    "id": "chat-248",
    "column": "you",
    "title": "起票案",
    "url": "https://github.com/acme/app",
    "ask": "どちらで起票するか",
    "detail": "おすすめ: A案で起票する\n根拠: 確認済み\n--- 起票本文 ---\nA案の件名\n\nA案の本文\n---\n--- B案で起票する場合の文面 ---\nB案の件名\n\nB案の本文\n---",
    "choices": ["A案で起票する", "B案で起票する"],
    "choiceBindings": {
        "A案で起票する": {"action": "external_post", "target": "acme/app", "kind": "post"},
        "B案で起票する": {"action": "external_post", "target": "acme/app", "kind": "post"},
    },
    "reply": "A案で起票する",
    "repliedAt": "2026-12-16T10:10:00Z",
}
err_248 = approval.validate_item_choice_bindings_scope("chat-248", bad_248, bad_248["choiceBindings"], choices=bad_248["choices"], require_choices=True)
assert err_248 and "A案で起票する" in err_248, err_248
p_248 = write_item("bad-248.json", bad_248)
try:
    grant(p_248)
    raise AssertionError("expected #248 SystemExit")
except SystemExit as exc:
    assert "A案で起票する" in str(exc) or "下書き" in str(exc), exc

# 3h. #258: 複数操作（label + reply 2 件 + ready_for_review）と下書き節の対応検査を board writes / validate_item_choice_bindings_scope で前倒し検知し、
#     一致時は yt.py exec が pulls/<n>/comments/<id>/replies と gh pr ready を正しく組み立て（detail 全文を PR コメントに漏らさない）
bad_258_ops = [
    {"action": "external_post", "target": "acme/app#77", "kind": "label", "value": "reviewed"},
    {"action": "external_post", "target": "acme/app#77", "kind": "reply", "value": "1001"},
    {"action": "external_post", "target": "acme/app#77", "kind": "reply", "value": "1002"},
    {"action": "external_post", "target": "acme/app#77", "kind": "ready_for_review"},
]
# 3 節あると返信 2 件と対応が決まらない → validate_item_choice_bindings_scope（board writes / board-guard）時点で弾く
err_3sec = approval.validate_item_choice_bindings_scope(
    "pr-acme-app-77",
    {
        "column": "you",
        "url": "https://github.com/acme/app/pull/77",
        "detail": "おすすめ: まとめて進める\n--- 返信1 ---\nA\n---\n--- 返信2 ---\nB\n---\n--- 余分な節3 ---\nC\n---",
    },
    {"まとめて進める": bad_258_ops},
    choices=["まとめて進める", "見送る"],
)
assert err_3sec and ("2 件" in err_3sec and "3 節" in err_3sec), f"expected 2 vs 3 mismatch error, got {err_3sec!r}"

# 1 節しかないのに返信 2 件も弾く（同じ文面の二重投稿防止）
err_1sec = approval.validate_item_choice_bindings_scope(
    "pr-acme-app-77",
    {
        "column": "you",
        "url": "https://github.com/acme/app/pull/77",
        "detail": "おすすめ: まとめて進める\n--- 返信 ---\nAだけ\n---",
    },
    {"まとめて進める": bad_258_ops},
    choices=["まとめて進める", "見送る"],
)
assert err_1sec and "2 件" in err_1sec, f"expected 2 replies with 1 section to fail, got {err_1sec!r}"

# 2 節揃っていれば通り、yt.py exec --dry-run が各操作に対応するコマンド（label / replies 1001 / replies 1002 / gh pr ready）を組み立てる
ok_258 = write_item("item258.json", {
    "id": "pr-acme-app-77",
    "title": "PR #77 返信と draft 解除",
    "url": "https://github.com/acme/app/pull/77",
    "ask": "bot スレッド 2 件に返信して draft を外しますか？",
    "detail": "おすすめ: まとめて進める\n根拠: 修正済み\n--- 返信 1 ---\n1 件目を修正しました。\n---\n--- 返信 2 ---\n2 件目も修正しました。\n---",
    "choices": ["まとめて進める", "見送る"],
    "choiceBindings": {"まとめて進める": bad_258_ops},
    "reply": "まとめて進める",
    "repliedAt": "2026-12-18T00:10:00Z",
})
assert approval.validate_item_choice_bindings_scope("pr-acme-app-77", json.load(open(ok_258, encoding="utf-8")), {"まとめて進める": bad_258_ops}, choices=["まとめて進める", "見送る"]) is None
g_258 = grant(ok_258)
_, d_op1 = exec_op.exec_approval(g_258["granted"], op_num=1, dry_run=True)
_, d_op2 = exec_op.exec_approval(g_258["granted"], op_num=2, dry_run=True)
_, d_op3 = exec_op.exec_approval(g_258["granted"], op_num=3, dry_run=True)
_, d_op4 = exec_op.exec_approval(g_258["granted"], op_num=4, dry_run=True)
assert d_op1["argv"] == ["gh", "pr", "edit", "77", "-R", "acme/app", "--add-label", "reviewed"], d_op1
assert d_op2["argv"] == ["gh", "api", "-X", "POST", "repos/acme/app/pulls/77/comments/1001/replies", "-f", "body=1 件目を修正しました。"], d_op2
assert d_op3["argv"] == ["gh", "api", "-X", "POST", "repos/acme/app/pulls/77/comments/1002/replies", "-f", "body=2 件目も修正しました。"], d_op3
assert d_op4["argv"] == ["gh", "pr", "ready", "77", "-R", "acme/app"], d_op4

# Codex pair レビュー回帰: (1) 区切り節のない単発 reply を弾く、(2) 空の見出し節を弾く、(3) 選択肢見出し付き「返信＋本文なし approve」で approve に返信文が漏れない
err_nodelim_reply = approval.validate_item_choice_bindings_scope(
    "pr-acme-app-78",
    {"column": "you", "url": "https://github.com/acme/app/pull/78", "detail": "おすすめ: 返信する\n内部メモのみ"},
    {"返信する": {"action": "external_post", "target": "acme/app#78", "kind": "reply", "value": "2001"}},
    choices=["返信する", "見送る"],
)
assert err_nodelim_reply and "区切り節" in err_nodelim_reply, err_nodelim_reply

err_empty_sec = approval.validate_item_choice_bindings_scope(
    "pr-acme-app-77",
    {"column": "you", "url": "https://github.com/acme/app/pull/77", "detail": "--- 返信1 ---\n1件目\n---\n--- 返信2 ---\n\n---"},
    {"まとめて進める": bad_258_ops},
    choices=["まとめて進める", "見送る"],
)
assert err_empty_sec and "空の節" in err_empty_sec, err_empty_sec

p_rep_apr = write_item("rep-apr.json", {
    "id": "pr-acme-app-79",
    "title": "PR #79",
    "url": "https://github.com/acme/app/pull/79",
    "ask": "返信して Approve しますか？",
    "detail": "おすすめ: 返信してApprove\n根拠: 確認済み\n--- 返信してApprove ---\n修正確認しました。\n---\n--- コメントのみ ---\n保留します。\n---",
    "choices": ["返信してApprove", "コメントのみ"],
    "choiceBindings": {
        "返信してApprove": [
            {"action": "external_post", "target": "acme/app#79", "kind": "reply", "value": "3001"},
            {"action": "external_post", "target": "acme/app#79", "kind": "approve"},
        ],
        "コメントのみ": {"action": "external_post", "target": "acme/app#79", "kind": "post"},
    },
    "reply": "返信してApprove",
    "repliedAt": "2026-12-18T00:20:00Z",
})
g_ra = grant(p_rep_apr)
_, d_ra1 = exec_op.exec_approval(g_ra["granted"], op_num=1, dry_run=True)
_, d_ra2 = exec_op.exec_approval(g_ra["granted"], op_num=2, dry_run=True)
assert d_ra1["argv"] == ["gh", "api", "-X", "POST", "repos/acme/app/pulls/79/comments/3001/replies", "-f", "body=修正確認しました。"], d_ra1
assert d_ra2["argv"] == ["gh", "pr", "review", "79", "-R", "acme/app", "--approve"], d_ra2

from yt.packs.github import _canonicalize_pr_diff
d_base = b"diff --git a/f.py b/f.py\nindex 1111111..2222222 100644\n--- a/f.py\n+++ b/f.py\n@@ -1,2 +1,2 @@ def foo():\n-    return 0\n+    return 1\n"
d_offset = b"diff --git a/f.py b/f.py\nindex 3333333..4444444 100644\n--- a/f.py\n+++ b/f.py\n@@ -18,2 +24,2 @@ def foo():\n-    return 0\n+    return 1\n"
d_indent = b"diff --git a/f.py b/f.py\nindex 3333333..4444444 100644\n--- a/f.py\n+++ b/f.py\n@@ -18,2 +24,2 @@ def foo():\n-    return 0\n+        return 1\n"
d_mode = b"diff --git a/f.py b/f.py\nindex 3333333..4444444 100755\n--- a/f.py\n+++ b/f.py\n@@ -18,2 +24,2 @@ def foo():\n-    return 0\n+    return 1\n"
d_other_fn = b"diff --git a/f.py b/f.py\nindex 3333333..4444444 100644\n--- a/f.py\n+++ b/f.py\n@@ -18,2 +24,2 @@ def bar():\n-    return 0\n+    return 1\n"
assert _canonicalize_pr_diff(d_base) == _canonicalize_pr_diff(d_offset)
assert _canonicalize_pr_diff(d_base) != _canonicalize_pr_diff(d_indent)
assert _canonicalize_pr_diff(d_base) != _canonicalize_pr_diff(d_mode)
assert _canonicalize_pr_diff(d_base) != _canonicalize_pr_diff(d_other_fn)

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
