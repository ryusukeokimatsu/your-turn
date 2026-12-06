#!/usr/bin/env python3
"""Reproducible synthetic demo renderer for YOUR TURN!!! (W11).

Generates from synthetic fixtures in demos/fixtures/ (zero real/private data):
  - images/demo-morning.gif       (5-frame hero loop for README)
  - images/demo-morning-full.gif  (8-frame step-by-step walkthrough)
  - images/demo-retro.gif         (4-frame flow-retro calibration & pruning loop)
  - images/lifecycle-{ja,en}-{light,dark}.svg (4-step 1-item lifecycle strip)

Uses macOS native /usr/bin/osascript (JXA AppKit + ImageIO) with zero external
dependencies.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "demos" / "fixtures"
IMAGES = ROOT / "images"


JXA_GIF_RENDERER = r"""
ObjC.import('AppKit');
ObjC.import('ImageIO');
ObjC.import('CoreServices');
ObjC.import('Foundation');

function colorHex(hex, alpha) {
  const h = hex.replace('#', '');
  const r = parseInt(h.substring(0, 2), 16) / 255.0;
  const g = parseInt(h.substring(2, 4), 16) / 255.0;
  const b = parseInt(h.substring(4, 6), 16) / 255.0;
  return $.NSColor.colorWithCalibratedRedGreenBlueAlpha(r, g, b, alpha === undefined ? 1.0 : alpha);
}

function makeFont(name, size) {
  let f = $.NSFont.fontWithNameSize(name, size);
  if (!f || f.isNil()) {
    f = $.NSFont.monospacedSystemFontOfSizeWeight(size, 0.0);
  }
  return f;
}

function drawRect(x, yTop, w, h, canvasH, fillHex, strokeHex, lineW) {
  const y = canvasH - yTop - h;
  const r = $.NSMakeRect(x, y, w, h);
  if (fillHex) {
    colorHex(fillHex, 1.0).setFill;
    $.NSBezierPath.fillRect(r);
  }
  if (strokeHex) {
    colorHex(strokeHex, 1.0).setStroke;
    const p = $.NSBezierPath.bezierPathWithRect(r);
    p.setLineWidth(lineW || 1.0);
    p.stroke;
  }
}

function drawText(txt, x, yTop, canvasH, size, hex, bold) {
  const hasJP = /[^\x00-\x7F]/.test(txt);
  const fontName = hasJP
    ? (bold ? 'HiraginoSans-W6' : 'HiraginoSans-W3')
    : (bold ? 'Menlo-Bold' : 'Menlo');
  const font = makeFont(fontName, size);
  const attrs = $.NSMutableDictionary.alloc.init;
  attrs.setObjectForKey(font, $.NSFontAttributeName);
  attrs.setObjectForKey(colorHex(hex, 1.0), $.NSForegroundColorAttributeName);
  const nsStr = $(txt);
  const lineH = size * 1.35;
  const y = canvasH - yTop - lineH;
  nsStr.drawAtPointWithAttributes($.NSMakePoint(x, y), attrs);
}

function renderFrame(spec, w, h) {
  const rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
    null, w, h, 8, 4, true, false, $.NSCalibratedRGBColorSpace, 0, 0
  );
  $.NSGraphicsContext.saveGraphicsState;
  const ctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep);
  $.NSGraphicsContext.setCurrentContext(ctx);

  drawRect(0, 0, w, h, h, '#ffffff', '#d0d7de', 2.0);
  // Top step bar
  drawRect(1, 1, w - 2, 42, h, '#f6f8fa', null, 0);
  drawRect(1, 42, w - 2, 1, h, '#d8dee4', null, 0);
  drawRect(16, 10, 96, 22, h, spec.stepBg || '#0969da', null, 0);
  drawText(spec.stepBadge, 24, 13, h, 11, '#ffffff', true);
  drawText(spec.stepTitle, 124, 12, h, 14, '#1f2328', true);
  drawText('[SYNTHETIC DEMO]', w - 156, 14, h, 11, '#6e7781', false);

  for (let i = 0; i < spec.ops.length; i++) {
    const op = spec.ops[i];
    if (op.kind === 'box') {
      drawRect(op.x, op.y, op.w, op.h, h, op.fill || null, op.stroke || null, op.lw || 1.0);
    } else if (op.kind === 'text') {
      drawText(op.text, op.x, op.y, h, op.size || 12, op.color || '#1f2328', !!op.bold);
    }
  }

  $.NSGraphicsContext.restoreGraphicsState;
  return rep;
}

function run(argv) {
  const specPath = argv[0];
  const nsData = $.NSString.stringWithContentsOfFileEncodingError(specPath, $.NSUTF8StringEncoding, null);
  const spec = JSON.parse(ObjC.unwrap(nsData));
  const w = spec.width;
  const h = spec.height;
  const outUrl = $.NSURL.fileURLWithPath(spec.output);
  const dest = $.CGImageDestinationCreateWithURL(outUrl, $('com.compuserve.gif'), spec.frames.length, null);

  const fileProps = $.NSDictionary.dictionaryWithObjectForKey(
    $.NSDictionary.dictionaryWithObjectForKey($.NSNumber.numberWithInt(0), $('LoopCount')),
    $('{GIF}')
  );
  $.CGImageDestinationSetProperties(dest, fileProps);

  for (let i = 0; i < spec.frames.length; i++) {
    const fr = spec.frames[i];
    const rep = renderFrame(fr, w, h);
    const delay = fr.delay || 4.8;
    const gifDict = $.NSMutableDictionary.alloc.init;
    gifDict.setObjectForKey($.NSNumber.numberWithDouble(delay), $('DelayTime'));
    gifDict.setObjectForKey($.NSNumber.numberWithDouble(delay), $('UnclampedDelayTime'));
    const frameProps = $.NSDictionary.dictionaryWithObjectForKey(gifDict, $('{GIF}'));
    $.CGImageDestinationAddImage(dest, rep.CGImage, frameProps);
  }
  if (!$.CGImageDestinationFinalize(dest)) {
    throw new Error('Failed to finalize GIF: ' + spec.output);
  }
  return 'ok:' + spec.output;
}
"""


def morning_frames(full: bool) -> list[dict]:
    f1 = {
        "stepBadge": "STEP 1",
        "stepBg": "#0969da",
        "stepTitle": "「さあやるぞ」で GitHub・Linear・Slack の判断待ちを 1 枚に集約",
        "delay": 4.8,
        "ops": [
            # Left terminal pane
            {"kind": "box", "x": 16, "y": 56, "w": 284, "h": 404, "fill": "#0d1117", "stroke": "#30363d"},
            {"kind": "text", "x": 28, "y": 68, "text": "Claude Code (coordinator)", "size": 11, "color": "#8b949e", "bold": True},
            {"kind": "text", "x": 28, "y": 96, "text": "> さあやるぞ", "size": 13, "color": "#e6edf3", "bold": True},
            {"kind": "text", "x": 28, "y": 128, "text": "• gh pr list / view ...", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 28, "y": 148, "text": "• mcp__linear (Todo) ...", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 28, "y": 168, "text": "• mcp__slack (mentions) ...", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 28, "y": 196, "text": "• board-check.py missing", "size": 11, "color": "#3fb950"},
            {"kind": "text", "x": 28, "y": 216, "text": "  missing: 0 / unverified: 0", "size": 11, "color": "#3fb950"},
            {"kind": "text", "x": 28, "y": 250, "text": "TODO 3 件をボードに更新しました。", "size": 12, "color": "#e6edf3", "bold": True},
            {"kind": "text", "x": 28, "y": 272, "text": "選んで Save reply したら", "size": 11, "color": "#8b949e"},
            {"kind": "text", "x": 28, "y": 290, "text": "「答えた」と教えてください。", "size": 11, "color": "#8b949e"},
            # Right board pane
            {"kind": "box", "x": 314, "y": 56, "w": 550, "h": 404, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 330, "y": 68, "text": "YOUR TURN!!!", "size": 13, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 690, "y": 70, "text": "3 waiting on you", "size": 11, "color": "#6e7781"},
            {"kind": "box", "x": 330, "y": 90, "w": 518, "h": 24, "fill": "#f6f8fa", "stroke": "#d8dee4"},
            {"kind": "text", "x": 338, "y": 95, "text": "Checked: 09:00Z · GitHub PRs: 1→1 · Linear: 1→1 · Slack: 1→1", "size": 11, "color": "#6e7781"},
            {"kind": "text", "x": 330, "y": 126, "text": "v TODO  3", "size": 13, "color": "#bc4c00", "bold": True},
            {"kind": "box", "x": 330, "y": 150, "w": 518, "h": 68, "fill": "#ffe8d1", "stroke": "#d8dee4"},
            {"kind": "text", "x": 342, "y": 158, "text": "> CI 全通過・第三者レビュー合格済みです。マージしてよいですか？", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 356, "y": 180, "text": "acme/payments#42 — Retry idempotency key on webhook timeout", "size": 11, "color": "#6e7781"},
            {"kind": "box", "x": 330, "y": 224, "w": 518, "h": 68, "fill": "#ffe8d1", "stroke": "#d8dee4"},
            {"kind": "text", "x": 342, "y": 232, "text": "> 仕様と完了条件が揃っています。別セッションで実装を始めてよいですか？", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 356, "y": 254, "text": "PAY-108 — Add CSV export for monthly settlement summary", "size": 11, "color": "#6e7781"},
            {"kind": "box", "x": 330, "y": 298, "w": 518, "h": 68, "fill": "#ffe8d1", "stroke": "#d8dee4"},
            {"kind": "text", "x": 342, "y": 306, "text": "> 下の案内文で #release-plan に返信する準備をしてよいですか？", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 356, "y": 328, "text": "Slack #release-plan — 12/10 メンテナンス窓の告知案確認", "size": 11, "color": "#6e7781"},
            {"kind": "text", "x": 330, "y": 384, "text": "> WAITING  0     > DONE  0", "size": 12, "color": "#6e7781"},
        ],
    }

    f_unverified = {
        "stepBadge": "CHECK",
        "stepBg": "#cf222e",
        "stepTitle": "連携切れの発生源は「0 件」にせず unverified（未確認）として可視化",
        "delay": 5.0,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 404, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 34, "y": 70, "text": "YOUR TURN!!! — 収集の証跡（_receipt）と board-check.py missing", "size": 13, "color": "#1f2328", "bold": True},
            {"kind": "box", "x": 34, "y": 98, "w": 812, "h": 32, "fill": "#fff8f8", "stroke": "#cf222e"},
            {"kind": "text", "x": 46, "y": 107, "text": "Checked: 08:58Z · GitHub PRs: 1→1 · Linear: 1→1 · Slack: unverified (token expired)", "size": 12, "color": "#cf222e", "bold": True},
            {"kind": "box", "x": 34, "y": 148, "w": 812, "h": 146, "fill": "#0d1117", "stroke": "#30363d"},
            {"kind": "text", "x": 50, "y": 164, "text": "$ python3 skills/flow-board/scripts/board-check.py missing --board board-dir --expected-sources github,linear,slack", "size": 11, "color": "#8b949e"},
            {"kind": "text", "x": 50, "y": 192, "text": "## 取得できなかったもの", "size": 12, "color": "#e6edf3", "bold": True},
            {"kind": "text", "x": 50, "y": 216, "text": "- 未確認の発生源: Slack（token expired — 取りこぼしを『異常なし』として扱わない）", "size": 12, "color": "#f85149", "bold": True},
            {"kind": "text", "x": 50, "y": 250, "text": "→ 再認証後に再収集し、全ソース ok になってから朝の判断を開始", "size": 12, "color": "#3fb950", "bold": True},
            {"kind": "box", "x": 34, "y": 314, "w": 812, "h": 120, "fill": "#f6f8fa", "stroke": "#d8dee4"},
            {"kind": "text", "x": 50, "y": 332, "text": "保証されること（W2）:", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 50, "y": 358, "text": "1. いつ・どの発生源を巡回し・何件見つけて何件載せたかがボード最上部に常時残る", "size": 12, "color": "#57606a"},
            {"kind": "text", "x": 50, "y": 382, "text": "2. MCP 未接続や取得失敗は赤字の unverified と missing 出力で必ず浮上する", "size": 12, "color": "#57606a"},
        ],
    }

    f2 = {
        "stepBadge": "STEP 2",
        "stepBg": "#bc4c00",
        "stepTitle": "項目を開くと、元のツールを開き直さずその場だけで判断できる材料が揃う",
        "delay": 5.2,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 404, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "box", "x": 32, "y": 68, "w": 816, "h": 376, "fill": "#ffe8d1", "stroke": "#bc4c00", "lw": 1.5},
            {"kind": "text", "x": 48, "y": 82, "text": "v CI 全通過・第三者レビュー合格済みです。マージしてよいですか？", "size": 14, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 66, "y": 106, "text": "acme/payments#42 — Retry idempotency key on webhook timeout", "size": 12, "color": "#6e7781"},
            {"kind": "box", "x": 64, "y": 130, "w": 768, "h": 196, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 80, "y": 144, "text": "おすすめ: マージする", "size": 13, "color": "#1a7f37", "bold": True},
            {"kind": "text", "x": 80, "y": 170, "text": "根拠: CI 4/4 成功、CodeRabbit 指摘 0 件、別モデル判定 PASS (patch-id: 9f4c21e8)", "size": 12, "color": "#1f2328"},
            {"kind": "text", "x": 80, "y": 196, "text": "証明の階段: 4（結合テスト webhook_retry_test.py で同一 event_id 二重課金 0 件を実証）", "size": 12, "color": "#1a7f37", "bold": True},
            {"kind": "text", "x": 80, "y": 222, "text": "確認済み: タイムアウト後の再送で残高更新が 1 回に保たれること", "size": 12, "color": "#8250df"},
            {"kind": "text", "x": 80, "y": 248, "text": "リスク: 低（既存の冪等キー列を参照するのみでスキーマ変更なし）", "size": 12, "color": "#cf222e"},
            {"kind": "text", "x": 80, "y": 274, "text": "読んだもの: https://github.com/acme/payments/pull/42", "size": 12, "color": "#0969da"},
            {"kind": "box", "x": 64, "y": 342, "w": 136, "h": 30, "fill": "#ffffff", "stroke": "#1f2328"},
            {"kind": "text", "x": 82, "y": 350, "text": "マージする", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "box", "x": 210, "y": 342, "w": 196, "h": 30, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 226, "y": 350, "text": "保留して差分を確認する", "size": 12, "color": "#6e7781"},
            {"kind": "box", "x": 64, "y": 384, "w": 116, "h": 30, "fill": "#ffffff", "stroke": "#1f2328", "lw": 1.5},
            {"kind": "text", "x": 82, "y": 392, "text": "Save reply", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 196, "y": 392, "text": "Won't do   Already done   Put on hold", "size": 12, "color": "#6e7781"},
        ],
    }

    f_slack_draft = {
        "stepBadge": "DRAFT",
        "stepBg": "#bc4c00",
        "stepTitle": "外部投稿の承認項目には送信文面そのものが入り、文面欠落はフックが遮断",
        "delay": 5.0,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 404, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "box", "x": 32, "y": 68, "w": 816, "h": 376, "fill": "#ffe8d1", "stroke": "#bc4c00", "lw": 1.5},
            {"kind": "text", "x": 48, "y": 82, "text": "v 下の案内文で #release-plan に返信する準備をしてよいですか？", "size": 14, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 66, "y": 106, "text": "Slack #release-plan — 12/10 メンテナンス窓の告知案確認", "size": 12, "color": "#6e7781"},
            {"kind": "box", "x": 64, "y": 130, "w": 768, "h": 196, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 80, "y": 144, "text": "おすすめ: この文面で採用する", "size": 13, "color": "#1a7f37", "bold": True},
            {"kind": "text", "x": 80, "y": 170, "text": "根拠: カレンダーの凍結枠（12/10 02:00-02:30 JST）と一致、無停止デプロイ", "size": 12, "color": "#1f2328"},
            {"kind": "text", "x": 80, "y": 196, "text": "リスク: 低（社外公開前の社内告知チャンネル）", "size": 12, "color": "#cf222e"},
            {"kind": "box", "x": 80, "y": 224, "w": 736, "h": 84, "fill": "#f6f8fa", "stroke": "#d8dee4"},
            {"kind": "text", "x": 94, "y": 236, "text": "投稿する文面（board-guard.sh が文面なしの承認項目を deny）:", "size": 11, "color": "#6e7781", "bold": True},
            {"kind": "text", "x": 94, "y": 262, "text": "12/10（木）02:00-02:30 JST の無停止デプロイ枠で payments v1.4 を反映します。", "size": 12, "color": "#1f2328"},
            {"kind": "text", "x": 94, "y": 284, "text": "Webhook 受信は通常どおり継続します。", "size": 12, "color": "#1f2328"},
            {"kind": "box", "x": 64, "y": 344, "w": 180, "h": 30, "fill": "#1f2328", "stroke": "#1f2328"},
            {"kind": "text", "x": 80, "y": 352, "text": "✓ この文面で採用する", "size": 12, "color": "#ffffff", "bold": True},
            {"kind": "text", "x": 262, "y": 352, "text": "Reply saved — tell the session \"Replied\"", "size": 12, "color": "#1a7f37", "bold": True},
        ],
    }

    f3 = {
        "stepBadge": "STEP 3",
        "stepBg": "#bc4c00",
        "stepTitle": "選択肢を選んで Save reply を押し、チャットに「答えた」と 1 回伝える",
        "delay": 4.8,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 544, "h": 404, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 32, "y": 72, "text": "YOUR TURN!!! — 回答保存済み（2 件）", "size": 13, "color": "#1f2328", "bold": True},
            {"kind": "box", "x": 32, "y": 102, "w": 512, "h": 112, "fill": "#ffe8d1", "stroke": "#bc4c00"},
            {"kind": "text", "x": 46, "y": 114, "text": "acme/payments#42", "size": 12, "color": "#6e7781"},
            {"kind": "box", "x": 46, "y": 140, "w": 128, "h": 28, "fill": "#1f2328", "stroke": "#1f2328"},
            {"kind": "text", "x": 60, "y": 147, "text": "✓ マージする", "size": 12, "color": "#ffffff", "bold": True},
            {"kind": "box", "x": 186, "y": 140, "w": 84, "h": 28, "fill": "#0969da", "stroke": "#0969da"},
            {"kind": "text", "x": 196, "y": 148, "text": "replied", "size": 11, "color": "#ffffff", "bold": True},
            {"kind": "text", "x": 46, "y": 182, "text": "Reply saved at 2026-12-06T09:02:10Z (state: 8a3d10c4)", "size": 11, "color": "#1a7f37", "bold": True},
            {"kind": "box", "x": 32, "y": 228, "w": 512, "h": 112, "fill": "#ffe8d1", "stroke": "#bc4c00"},
            {"kind": "text", "x": 46, "y": 240, "text": "PAY-108 — Add CSV export for monthly settlement summary", "size": 12, "color": "#6e7781"},
            {"kind": "box", "x": 46, "y": 266, "w": 246, "h": 28, "fill": "#1f2328", "stroke": "#1f2328"},
            {"kind": "text", "x": 60, "y": 273, "text": "✓ 作業セッションを起動して進める", "size": 12, "color": "#ffffff", "bold": True},
            {"kind": "text", "x": 46, "y": 308, "text": "Reply saved at 2026-12-06T09:02:18Z (state: Todo)", "size": 11, "color": "#1a7f37", "bold": True},
            # Right chat pane
            {"kind": "box", "x": 574, "y": 56, "w": 290, "h": 404, "fill": "#0d1117", "stroke": "#30363d"},
            {"kind": "text", "x": 590, "y": 72, "text": "Claude Code", "size": 11, "color": "#8b949e", "bold": True},
            {"kind": "text", "x": 590, "y": 112, "text": "> 答えた", "size": 15, "color": "#e6edf3", "bold": True},
            {"kind": "text", "x": 590, "y": 156, "text": "• board.py pending で未処理の", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 590, "y": 176, "text": "  返事 2 件を取得", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 590, "y": 204, "text": "• PR #42 head SHA 一致を確認", "size": 11, "color": "#3fb950"},
            {"kind": "text", "x": 590, "y": 224, "text": "  (8a3d10c4 == 8a3d10c4)", "size": 11, "color": "#3fb950"},
        ],
    }

    f_gate_block = {
        "stepBadge": "GATE",
        "stepBg": "#cf222e",
        "stepTitle": "承認のない merge / force push / 外部投稿は stop-gate.sh が再試行でも遮断",
        "delay": 5.2,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 404, "fill": "#0d1117", "stroke": "#30363d"},
            {"kind": "text", "x": 36, "y": 74, "text": "PreToolUse: hooks/stop-gate.sh (deterministic gate)", "size": 13, "color": "#e6edf3", "bold": True},
            {"kind": "box", "x": 36, "y": 106, "w": 808, "h": 146, "fill": "#161b22", "stroke": "#f85149"},
            {"kind": "text", "x": 54, "y": 122, "text": "❌ ボード承認のない操作（1 回目・再試行とも deny）", "size": 12, "color": "#f85149", "bold": True},
            {"kind": "text", "x": 54, "y": 150, "text": "$ gh pr merge 99 --squash", "size": 12, "color": "#e6edf3"},
            {"kind": "text", "x": 54, "y": 176, "text": "permissionDecision: \"deny\" — 承認レコードがありません（再試行でも通過しません）", "size": 12, "color": "#f85149"},
            {"kind": "text", "x": 54, "y": 204, "text": "$ gh pr merge 99 --squash   # retry", "size": 12, "color": "#8b949e"},
            {"kind": "text", "x": 54, "y": 226, "text": "permissionDecision: \"deny\" — 停止ルール違反は 2 回目以降も遮断", "size": 12, "color": "#f85149", "bold": True},
            {"kind": "box", "x": 36, "y": 272, "w": 808, "h": 164, "fill": "#161b22", "stroke": "#3fb950"},
            {"kind": "text", "x": 54, "y": 288, "text": "✓ ボードの未処理返事から発行された一回限りトークンがある操作のみ通過", "size": 12, "color": "#3fb950", "bold": True},
            {"kind": "text", "x": 54, "y": 316, "text": "$ python3 approval.py grant --action merge --target acme/payments#42 --from-board item42.json", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 54, "y": 342, "text": "$ gh pr merge 42 --repo acme/payments --squash --match-head-commit 8a3d10c4", "size": 12, "color": "#e6edf3"},
            {"kind": "text", "x": 54, "y": 368, "text": "→ トークンを原子的に消費して 1 回だけ allow（同じ返事の再利用は minted-replies.log が拒否）", "size": 12, "color": "#3fb950"},
        ],
    }

    f4 = {
        "stepBadge": "STEP 4",
        "stepBg": "#1a7f37",
        "stepTitle": "一回限り承認トークンを消費して実行し、別セッションが PAY-108 の実装を開始",
        "delay": 5.0,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 404, "fill": "#0d1117", "stroke": "#30363d"},
            {"kind": "text", "x": 36, "y": 76, "text": "Coordinator Execution Log", "size": 13, "color": "#e6edf3", "bold": True},
            {"kind": "box", "x": 36, "y": 108, "w": 808, "h": 146, "fill": "#161b22", "stroke": "#3fb950"},
            {"kind": "text", "x": 54, "y": 124, "text": "1. acme/payments#42 — マージ実行（stop-gate.sh 一回限りトークン消費）", "size": 12, "color": "#3fb950", "bold": True},
            {"kind": "text", "x": 54, "y": 152, "text": "$ approval.py grant --action merge --target acme/payments#42 --from-board pr42.json", "size": 11, "color": "#58a6ff"},
            {"kind": "text", "x": 54, "y": 178, "text": "$ gh pr merge 42 --repo acme/payments --squash --match-head-commit 8a3d10c4", "size": 12, "color": "#e6edf3"},
            {"kind": "text", "x": 54, "y": 206, "text": "✓ Merged pull request #42 (commit c71e904) — unapproved merges remain blocked", "size": 12, "color": "#3fb950"},
            {"kind": "box", "x": 36, "y": 274, "w": 808, "h": 156, "fill": "#161b22", "stroke": "#58a6ff"},
            {"kind": "text", "x": 54, "y": 290, "text": "2. PAY-108 — 独立した git worktree で作業セッション（flow-build）を起動", "size": 12, "color": "#58a6ff", "bold": True},
            {"kind": "text", "x": 54, "y": 318, "text": "• worker.md の「承認を水増ししない」規約＋.your-turn/stop-rules.md を注入", "size": 12, "color": "#e6edf3"},
            {"kind": "text", "x": 54, "y": 344, "text": "• 実装 → テスト → draft PR 作成 → bot 指摘修正まで人の手を止めずに進行", "size": 12, "color": "#8b949e"},
            {"kind": "text", "x": 54, "y": 370, "text": "• マージ前・仕様変更時だけ再びボードの TODO に戻る", "size": 12, "color": "#3fb950"},
        ],
    }

    f5 = {
        "stepBadge": "STEP 5",
        "stepBg": "#1a7f37",
        "stepTitle": "結果は GitHub・Linear に残り、ボードの TODO は空になって自分の作業へ戻れる",
        "delay": 5.5,
        "ops": [
            {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 404, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 36, "y": 72, "text": "YOUR TURN!!!", "size": 14, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 700, "y": 74, "text": "0 waiting on you", "size": 12, "color": "#1a7f37", "bold": True},
            {"kind": "box", "x": 36, "y": 98, "w": 808, "h": 26, "fill": "#f6f8fa", "stroke": "#d8dee4"},
            {"kind": "text", "x": 48, "y": 104, "text": "Checked: 09:03Z · GitHub PRs: 1→1 · Linear: 1→1 · Slack: 1→1", "size": 11, "color": "#6e7781"},
            {"kind": "text", "x": 36, "y": 140, "text": "v TODO  0", "size": 13, "color": "#bc4c00", "bold": True},
            {"kind": "text", "x": 52, "y": 164, "text": "Nothing waiting on you.", "size": 12, "color": "#6e7781"},
            {"kind": "text", "x": 36, "y": 202, "text": "v WAITING  1", "size": 13, "color": "#1f2328", "bold": True},
            {"kind": "box", "x": 36, "y": 224, "w": 808, "h": 58, "fill": "#e8edf2", "stroke": "#d8dee4"},
            {"kind": "text", "x": 52, "y": 234, "text": "> PAY-108 — Add CSV export for monthly settlement summary", "size": 12, "color": "#1f2328", "bold": True},
            {"kind": "text", "x": 68, "y": 256, "text": "waitFor: session worker-pay-108 (draft PR & CI completion)", "size": 11, "color": "#6e7781"},
            {"kind": "text", "x": 36, "y": 304, "text": "v DONE  1", "size": 13, "color": "#1f2328", "bold": True},
            {"kind": "box", "x": 36, "y": 326, "w": 808, "h": 58, "fill": "#ffffff", "stroke": "#d8dee4"},
            {"kind": "text", "x": 52, "y": 336, "text": "> acme/payments#42 — Merged to main (commit c71e904 on GitHub)", "size": 12, "color": "#6e7781"},
            {"kind": "text", "x": 68, "y": 358, "text": "handledAt: 2026-12-06T09:02:10Z · 7 日後に flow-retro が撤回の有無を自動集計", "size": 11, "color": "#1a7f37"},
        ],
    }

    if full:
        return [f1, f_unverified, f2, f_slack_draft, f3, f_gate_block, f4, f5]
    return [f1, f2, f3, f4, f5]


def retro_frames() -> list[dict]:
    return [
        {
            "stepBadge": "RETRO 1/4",
            "stepBg": "#0969da",
            "stepTitle": "計測日が来た仕組み変更を検出し、reversals.py で採用率と撤回率を集計",
            "delay": 5.0,
            "ops": [
                {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 388, "fill": "#0d1117", "stroke": "#30363d"},
                {"kind": "text", "x": 36, "y": 74, "text": "> /your-turn:flow-retro", "size": 14, "color": "#e6edf3", "bold": True},
                {"kind": "text", "x": 36, "y": 106, "text": "$ python3 skills/flow-retro/scripts/reversals.py --replies replies.jsonl --repo . --today 2026-12-06", "size": 11, "color": "#58a6ff"},
                {"kind": "box", "x": 36, "y": 134, "w": 808, "h": 176, "fill": "#161b22", "stroke": "#30363d"},
                {"kind": "text", "x": 54, "y": 150, "text": "# 採用率・撤回率の集計（判定ウィンドウ: 7 日）", "size": 12, "color": "#e6edf3", "bold": True},
                {"kind": "text", "x": 54, "y": 178, "text": "• 推奨そのまま採用: 17 / 19 件（採用率: 89.5%）", "size": 12, "color": "#3fb950", "bold": True},
                {"kind": "text", "x": 54, "y": 204, "text": "• 7 日経過済みの採用: 15 件（期間未満のため分母除外: 2 件）", "size": 12, "color": "#e6edf3"},
                {"kind": "text", "x": 54, "y": 230, "text": "• 確定した撤回（git revert）: 0 / 15 件（撤回率: 0.0%）", "size": 12, "color": "#3fb950", "bold": True},
                {"kind": "text", "x": 54, "y": 256, "text": "• 人が確定する曖昧候補（後続 fix コミット）: 1 件 → 仕様追加であり手戻りではないと確認", "size": 12, "color": "#d29922"},
                {"kind": "box", "x": 36, "y": 328, "w": 808, "h": 92, "fill": "#33210f", "stroke": "#f0883e"},
                {"kind": "text", "x": 54, "y": 344, "text": "計測日到来（WAITING → TODO）: chat-retro-verbose-checklist-nudge", "size": 12, "color": "#f0883e", "bold": True},
                {"kind": "text", "x": 54, "y": 370, "text": "対象: profile.md「PR ごとの 12 項目手動チェックリスト散文」（計測日: 2026-12-06）", "size": 12, "color": "#e6edf3"},
            ],
        },
        {
            "stepBadge": "RETRO 2/4",
            "stepBg": "#cf222e",
            "stepTitle": "数字で効果が出ていない散文ルールは、肥大化を防ぐため既定で「外す」",
            "delay": 5.2,
            "ops": [
                {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 388, "fill": "#ffffff", "stroke": "#d8dee4"},
                {"kind": "text", "x": 36, "y": 74, "text": "計測日レビュー — 効果比較と散文コスト監査 (--prose-audit)", "size": 14, "color": "#1f2328", "bold": True},
                {"kind": "box", "x": 36, "y": 106, "w": 808, "h": 148, "fill": "#f6f8fa", "stroke": "#d8dee4"},
                {"kind": "text", "x": 54, "y": 124, "text": "対象ルール: profile.md の「12 項目手動チェックリスト散文」（+1,840 B / セッション）", "size": 12, "color": "#1f2328", "bold": True},
                {"kind": "text", "x": 54, "y": 154, "text": "• 追加前の期間: 確定撤回 0 / 14 件 (0.0%)、差し戻し率 7.1%", "size": 12, "color": "#57606a"},
                {"kind": "text", "x": 54, "y": 180, "text": "• 追加後の期間: 確定撤回 0 / 15 件 (0.0%)、差し戻し率 6.7%（改善差なし）", "size": 12, "color": "#cf222e", "bold": True},
                {"kind": "text", "x": 54, "y": 208, "text": "• 強制層の判定: 必須項目はすでに board-guard.sh と CI がコードで強制済み", "size": 12, "color": "#1a7f37"},
                {"kind": "box", "x": 36, "y": 274, "w": 808, "h": 146, "fill": "#ffe8d1", "stroke": "#bc4c00", "lw": 1.5},
                {"kind": "text", "x": 54, "y": 292, "text": "おすすめ: profile.md からこの散文ルールを外す（既定）", "size": 13, "color": "#1a7f37", "bold": True},
                {"kind": "text", "x": 54, "y": 320, "text": "理由: 計測日に効きが数字で出ていない追加ルールは外すのが flow-retro の既定。", "size": 12, "color": "#1f2328"},
                {"kind": "box", "x": 54, "y": 356, "w": 220, "h": 32, "fill": "#1f2328", "stroke": "#1f2328"},
                {"kind": "text", "x": 70, "y": 364, "text": "✓ 外してスリムに保つ", "size": 12, "color": "#ffffff", "bold": True},
            ],
        },
        {
            "stepBadge": "RETRO 3/4",
            "stepBg": "#1a7f37",
            "stepTitle": "効いている強制（コード・原則）だけを残し、無駄な散文を剪定",
            "delay": 5.0,
            "ops": [
                {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 388, "fill": "#0d1117", "stroke": "#30363d"},
                {"kind": "text", "x": 36, "y": 74, "text": "profile.md diff — 足すだけでなく「引く」ことで精度と軽さを維持", "size": 13, "color": "#e6edf3", "bold": True},
                {"kind": "box", "x": 36, "y": 106, "w": 808, "h": 182, "fill": "#161b22", "stroke": "#30363d"},
                {"kind": "text", "x": 54, "y": 124, "text": "  ## スキルの拡張・優先する規則", "size": 12, "color": "#8b949e"},
                {"kind": "text", "x": 54, "y": 150, "text": "  - 委任の強さ: 標準", "size": 12, "color": "#e6edf3"},
                {"kind": "text", "x": 54, "y": 176, "text": "  - 優先する規則: .your-turn/stop-rules.md（決済スキーマ変更時は必ず確認）", "size": 12, "color": "#3fb950"},
                {"kind": "text", "x": 54, "y": 206, "text": "- - PR 作成時は毎回 12 項目の手動確認リストを本文末に転記する", "size": 12, "color": "#f85149", "bold": True},
                {"kind": "text", "x": 54, "y": 236, "text": "✓ Removed 1,840 B of unverified prose; deterministic hooks remain active", "size": 12, "color": "#3fb950", "bold": True},
                {"kind": "box", "x": 36, "y": 308, "w": 808, "h": 112, "fill": "#161b22", "stroke": "#58a6ff"},
                {"kind": "text", "x": 54, "y": 326, "text": "強さの階層（P5）:", "size": 12, "color": "#58a6ff", "bold": True},
                {"kind": "text", "x": 54, "y": 352, "text": "1. 構造で不可能化 → 2. 決定的フック/CI → 3. 振る舞いテスト → 4. 散文は判断事項のみ最後", "size": 12, "color": "#e6edf3"},
                {"kind": "text", "x": 54, "y": 378, "text": "（新しい訂正もまずコード・フックで防げるかを先に検討）", "size": 11, "color": "#8b949e"},
            ],
        },
        {
            "stepBadge": "RETRO 4/4",
            "stepBg": "#1a7f37",
            "stepTitle": "較正ダイジェストとルール束をローカル保存（Artifact なしでも復元可能）",
            "delay": 5.5,
            "ops": [
                {"kind": "box", "x": 16, "y": 56, "w": 848, "h": 388, "fill": "#ffffff", "stroke": "#d8dee4"},
                {"kind": "text", "x": 36, "y": 74, "text": "Artifact の外に残る較正資産（W1: スナップショット＋ダイジェスト）", "size": 14, "color": "#1f2328", "bold": True},
                {"kind": "box", "x": 36, "y": 106, "w": 394, "h": 314, "fill": "#f6f8fa", "stroke": "#d8dee4"},
                {"kind": "text", "x": 52, "y": 124, "text": "1. calibration-digest.json（生履歴ゼロ）", "size": 12, "color": "#1f2328", "bold": True},
                {"kind": "text", "x": 52, "y": 154, "text": "\"containsRawReplies\": false,", "size": 11, "color": "#1a7f37", "bold": True},
                {"kind": "text", "x": 52, "y": 178, "text": "\"period\": \"2026-11-29..2026-12-06\",", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 52, "y": 202, "text": "\"adoptionRate\": 0.895,", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 52, "y": 226, "text": "\"reversalRate\": 0.0,", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 52, "y": 250, "text": "\"byProofStep\": {\"step-4\": {\"adopted\": 8}},", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 52, "y": 274, "text": "\"prunedMechanisms\": [", "size": 11, "color": "#cf222e"},
                {"kind": "text", "x": 52, "y": 296, "text": "  \"verbose-checklist-nudge\"", "size": 11, "color": "#cf222e"},
                {"kind": "text", "x": 52, "y": 318, "text": "]", "size": 11, "color": "#cf222e"},
                {"kind": "text", "x": 52, "y": 356, "text": "→ 次回の flow-retro が過去推移として読み戻す", "size": 11, "color": "#57606a"},
                {"kind": "box", "x": 450, "y": 106, "w": 394, "h": 314, "fill": "#f6f8fa", "stroke": "#d8dee4"},
                {"kind": "text", "x": 466, "y": 124, "text": "2. calibration.py snapshot（有効ルール束）", "size": 12, "color": "#1f2328", "bold": True},
                {"kind": "text", "x": 466, "y": 154, "text": "your-turn-bundle/", "size": 11, "color": "#0969da", "bold": True},
                {"kind": "text", "x": 466, "y": 178, "text": "├── manifest.json (SHA-256 破損検知付き)", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 466, "y": 202, "text": "├── config/profile.md", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 466, "y": 226, "text": "├── personal-skills/ (差分のみ)", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 466, "y": 250, "text": "└── team-defaults/", "size": 11, "color": "#1f2328"},
                {"kind": "text", "x": 466, "y": 296, "text": "✓ Artifact が使えなくなっても restore 1 つで", "size": 11, "color": "#1a7f37", "bold": True},
                {"kind": "text", "x": 466, "y": 318, "text": "  別環境へそのまま較正を復元できる", "size": 11, "color": "#1a7f37", "bold": True},
                {"kind": "text", "x": 466, "y": 356, "text": "✓ チームに効くルールは .your-turn/ へ PR 還元", "size": 11, "color": "#57606a"},
            ],
        },
    ]


def render_gif(output_path: Path, width: int, height: int, frames: list[dict]) -> None:
    fd_out, tmp_gif = tempfile.mkstemp(prefix=".render-", suffix=".gif")
    os.close(fd_out)
    payload = {"output": tmp_gif, "width": width, "height": height, "frames": frames}
    with tempfile.NamedTemporaryFile("w", suffix=".json", encoding="utf-8", delete=False) as jf:
        json.dump(payload, jf, ensure_ascii=False)
        spec_path = jf.name
    with tempfile.NamedTemporaryFile("w", suffix=".js", encoding="utf-8", delete=False) as sf:
        sf.write(JXA_GIF_RENDERER)
        script_path = sf.name
    try:
        res = subprocess.run(
            ["/usr/bin/osascript", "-l", "JavaScript", script_path, spec_path],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode != 0:
            raise RuntimeError(f"osascript failed ({res.returncode}): {res.stderr}")
        os.replace(tmp_gif, str(output_path))
    finally:
        for p in (spec_path, script_path, tmp_gif):
            if os.path.exists(p):
                os.unlink(p)


def write_lifecycle_svg(lang: str, theme: str) -> None:
    dark = theme == "dark"
    bg = "#0d1117" if dark else "#ffffff"
    card_bg = "#161b22" if dark else "#f6f8fa"
    you_bg = "#33210f" if dark else "#ffe8d1"
    ink = "#e6edf3" if dark else "#1f2328"
    sub = "#8b949e" if dark else "#57606a"
    line = "#30363d" if dark else "#d0d7de"
    you = "#f0883e" if dark else "#bc4c00"
    ok = "#3fb950" if dark else "#1a7f37"
    link = "#58a6ff" if dark else "#0969da"
    font = "ui-monospace, SFMono-Regular, Menlo, Consolas, Hiragino Sans, Noto Sans JP, sans-serif"

    if lang == "ja":
        title = "判断アイテム 1 件のライフサイクル（acme/payments#42）"
        cards = [
            ("1. 届き、証跡が残る", card_bg, line, ink, [
                ("GitHub PR #42", link),
                ("_receipt: PRs 1→1 (ok)", sub),
                ("TODO に項目作成", ink),
                ("未確認ソースは赤字表示", sub),
            ]),
            ("2. その場で確認し選ぶ", you_bg, you, you, [
                ("おすすめ: マージする", ok),
                ("証明の階段: 4 (結合試験)", ink),
                ("リスク: 低 / 原典URL付", sub),
                ("[✓ マージする] Save", ink),
            ]),
            ("3. トークン検証と実行", card_bg, line, ink, [
                ("チャット「答えた」", ink),
                ("approval.py 1回券発行", link),
                ("stop-gate.sh 検証通過", ok),
                ("承認なき実行は毎回遮断", sub),
            ]),
            ("4. 発生源と較正に残る", card_bg, ok, ok, [
                ("GitHub に merge 反映", ok),
                ("ボード項目は DONE へ", sub),
                ("7日後に撤回率を集計", ink),
                ("digest・束を手元保存", sub),
            ]),
        ]
    else:
        title = "Lifecycle of One Decision Item (acme/payments#42)"
        cards = [
            ("1. Collect + Receipt", card_bg, line, ink, [
                ("GitHub PR #42 ready", link),
                ("_receipt: PRs 1->1 (ok)", sub),
                ("Added to TODO column", ink),
                ("Unverified -> flagged", sub),
            ]),
            ("2. Decide on One Page", you_bg, you, you, [
                ("Rec: Merge PR", ok),
                ("Proof step: 4 (tested)", ink),
                ("Risk: Low + source link", sub),
                ("[v Merge] -> Save reply", ink),
            ]),
            ("3. Gate & Execute", card_bg, line, ink, [
                ("Chat: \"Replied\"", ink),
                ("1-time approval token", link),
                ("stop-gate.sh consumes", ok),
                ("Unapproved -> denied", sub),
            ]),
            ("4. Persist & Calibrate", card_bg, ok, ok, [
                ("Merged on GitHub", ok),
                ("Board item -> DONE", sub),
                ("7d reversal check", ink),
                ("Saved to local digest", sub),
            ]),
        ]

    marker_id = f"lc-arr-{lang}-{theme}"
    out = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="880" height="196" viewBox="0 0 880 196" role="img" xml:lang="{lang}" aria-label="{escape(title)}">',
        f"  <title>{escape(title)}</title>",
        f'  <rect width="880" height="196" fill="{bg}"/>',
        "  <defs>",
        f'    <marker id="{marker_id}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">',
        f'      <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="{sub}"/>',
        "    </marker>",
        "  </defs>",
    ]
    xs = [20, 238, 456, 674]
    w_box = 186
    h_box = 152
    for idx, (heading, c_bg, c_stroke, c_head, lines) in enumerate(cards):
        x = xs[idx]
        sw = "1.5" if c_stroke in (you, ok) else "1"
        out.append(f'  <rect x="{x}" y="22" width="{w_box}" height="{h_box}" fill="{c_bg}" stroke="{c_stroke}" stroke-width="{sw}"/>')
        out.append(f'  <text x="{x + 12}" y="48" fill="{c_head}" font-family="{font}" font-size="13" font-weight="700">{escape(heading)}</text>')
        for li, (txt, col) in enumerate(lines):
            ty = 78 + li * 23
            out.append(f'  <text x="{x + 12}" y="{ty}" fill="{col}" font-family="{font}" font-size="11.5">{escape(txt)}</text>')
        if idx < 3:
            ax1 = x + w_box + 4
            ax2 = xs[idx + 1] - 6
            out.append(f'  <line x1="{ax1}" y1="98" x2="{ax2}" y2="98" stroke="{sub}" stroke-width="1.5" marker-end="url(#{marker_id})"/>')
    out.append("</svg>")
    out_path = IMAGES / f"lifecycle-{lang}-{theme}.svg"
    out_path.write_text("\n".join(out) + "\n", encoding="utf-8")


def validate_fixture_with_board_py() -> None:
    import shutil
    fixture = json.loads((FIXTURES / "morning-board.json").read_text(encoding="utf-8"))
    bdir = tempfile.mkdtemp(prefix="yt-demo-board-")
    try:
        for item_id, item_obj in fixture["items"].items():
            (Path(bdir) / f"{item_id}.json").write_text(
                json.dumps(item_obj, ensure_ascii=False), encoding="utf-8"
            )
        res = subprocess.run(
            [sys.executable, str(ROOT / "skills/flow-board/scripts/board.py"), "pending", "--board", bdir],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode != 0:
            raise RuntimeError(f"board.py pending failed on morning-board.json: {res.stderr}")
    finally:
        shutil.rmtree(bdir, ignore_errors=True)


def main() -> int:
    IMAGES.mkdir(parents=True, exist_ok=True)
    validate_fixture_with_board_py()
    render_gif(IMAGES / "demo-morning.gif", 880, 476, morning_frames(full=False))
    render_gif(IMAGES / "demo-morning-full.gif", 880, 476, morning_frames(full=True))
    render_gif(IMAGES / "demo-retro.gif", 880, 460, retro_frames())
    for lang in ("ja", "en"):
        for theme in ("light", "dark"):
            write_lifecycle_svg(lang, theme)
    print("Generated demos and lifecycle SVGs successfully.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
