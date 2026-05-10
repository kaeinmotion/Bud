import 'dart:async';

import '../state/chat_state.dart';
import 'llm_service.dart';

/// Tiered conversation compaction for long-running chats.
///
/// **Tier 1 — extractive** (`condense`): cheap, deterministic. Pulls
/// questions, decisions, code fences, and proper nouns from messages that
/// fell out of the prompt window. Always runs.
///
/// **Tier 2 — LLM rolling summary** (`summarize`): kicks off a one-shot LLM
/// call to produce / merge a rolling summary. Only triggered when the number
/// of dropped messages crosses [llmTierThreshold]. The result is persisted
/// on the conversation and injected as system preamble on subsequent turns.
class ContextCompactor {
  static const int llmTierThreshold = 50;

  static const int _extractiveCharBudget = 1800;
  static const int _summaryMaxTokens = 280;

  /// Extractive condensation. Returns null when [dropped] is empty or no
  /// content survives the filters.
  static String? condense(List<ChatMessage> dropped) {
    if (dropped.isEmpty) return null;

    final picks = <String>[];
    int chars = 0;

    void add(String line) {
      if (line.isEmpty) return;
      if (chars + line.length + 1 > _extractiveCharBudget) return;
      picks.add(line);
      chars += line.length + 1;
    }

    final questionRx = RegExp(r'.+\?\s*$');
    final durableRx = RegExp(
      r'\b(remember|prefer|preference|my name is|call me|i like|i want|decision|decided|todo|follow up|deadline)\b',
      caseSensitive: false,
    );
    final codeFence = RegExp(r'```[\s\S]*?```');
    final entityRx =
        RegExp(r'\b([A-Z][A-Za-z0-9]{2,}(?:\s+[A-Z][A-Za-z0-9]{2,}){0,3})\b');
    final entitiesSeen = <String>{};

    // Walk newest → oldest so the most relevant material lands first when
    // truncated. Within each message, preserve original order.
    for (int i = dropped.length - 1; i >= 0; i--) {
      final msg = dropped[i];
      final body = msg.content.trim();
      if (body.isEmpty) continue;
      final tag = msg.role == MessageRole.user ? 'U' : 'A';

      // Code fences first — preserved verbatim, capped per fence.
      for (final m in codeFence.allMatches(body)) {
        final block = m.group(0)!;
        final clip =
            block.length > 220 ? '${block.substring(0, 220)}…```' : block;
        add('$tag(code): $clip');
      }

      // Question lines — these are decisions/intents the model should remember.
      for (final raw in body.split('\n')) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        if (durableRx.hasMatch(line)) {
          add('$tag(fact): ${_clip(line, 150)}');
        }
        if (questionRx.hasMatch(line)) {
          add('$tag(?): ${_clip(line, 120)}');
        }
      }

      // Capitalized multi-word entities — names, places, project IDs.
      for (final m in entityRx.allMatches(body)) {
        final ent = m.group(0)!;
        if (ent.length < 4) continue;
        if (entitiesSeen.add(ent.toLowerCase())) {
          add('•$ent');
        }
      }

      // Always keep a one-line gist of the message itself.
      add('$tag: ${_clip(body.replaceAll('\n', ' '), 110)}');
      if (chars >= _extractiveCharBudget) break;
    }

    if (picks.isEmpty) return null;
    // We walked newest-first; flip back to chronological-ish order.
    return picks.reversed.join('\n');
  }

  /// Produce a fresh rolling summary of [dropped]. If [previous] is non-null,
  /// merges it with the new segment so summaries stay bounded.
  ///
  /// Returns null on any failure — caller should fall back to extractive.
  static Future<String?> summarize({
    required LlmService llm,
    required List<ChatMessage> dropped,
    String? previous,
  }) async {
    if (!llm.isLoaded || dropped.isEmpty) return null;

    final segment = StringBuffer();
    for (final m in dropped) {
      if (m.content.trim().isEmpty) continue;
      final tag = m.role == MessageRole.user ? 'User' : 'Assistant';
      segment.writeln('$tag: ${_clip(m.content, 600)}');
    }
    if (segment.isEmpty) return null;

    final prompt = previous == null || previous.trim().isEmpty
        ? '<|im_start|>system\nYou are a careful note-taker. Summarize the '
            'conversation segment below in <= 250 tokens. Preserve facts, '
            'decisions, named entities, and unresolved questions. Use '
            'compact bullet points. No preamble.<|im_end|>\n'
            '<|im_start|>user\n${segment.toString()}<|im_end|>\n'
            '<|im_start|>assistant\n'
        : '<|im_start|>system\nMerge the existing summary and the new '
            'segment into a single summary <= 280 tokens. Drop redundant '
            'lines, keep the most recent contradicting info, preserve '
            'entities and unresolved questions. Compact bullets only.'
            '<|im_end|>\n'
            '<|im_start|>user\nEXISTING:\n$previous\n\nNEW SEGMENT:\n'
            '${segment.toString()}<|im_end|>\n<|im_start|>assistant\n';

    final buf = StringBuffer();
    try {
      final stream = llm.chat(
        prompt,
        temperature: 0.3,
        maxTokens: _summaryMaxTokens,
        topP: 0.9,
        repeatPenalty: 1.05,
      );
      await for (final tok in stream) {
        buf.write(tok);
        if (buf.length > 4000) break; // safety cap on model misbehaviour
      }
    } catch (_) {
      return null;
    }
    final out = buf.toString().trim();
    if (out.isEmpty) return null;
    return _stripStops(out);
  }

  static String _clip(String s, int n) =>
      s.length <= n ? s : '${s.substring(0, n)}…';

  static String _stripStops(String s) {
    const stops = ['<|im_end|>', '<|endoftext|>', '<|eot_id|>', '</s>'];
    for (final st in stops) {
      final i = s.indexOf(st);
      if (i != -1) return s.substring(0, i).trimRight();
    }
    return s;
  }
}
