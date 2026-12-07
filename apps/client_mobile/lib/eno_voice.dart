import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Shared TTS voice selector so the main app and the Android floating overlay
/// card always speak with the exact same voice model.
Future<void> configureEnoVoice(
  FlutterTts tts, {
  required String persona,
  String? savedAssistVoice,
}) async {
  final p = persona.trim().toLowerCase();
  final bool isHinglish =
      p.contains('hinglish') ||
      (p == 'eno' && savedAssistVoice == 'hinglish');
  final bool wantFemale = p.startsWith('lucy');

  final locale = isHinglish ? 'en-IN' : 'en-GB';
  final rate = isHinglish ? 0.50 : 0.48;
  final pitch = wantFemale ? 1.02 : (isHinglish ? 0.95 : 0.94);

  try {
    await tts.setLanguage(locale);
    await tts.setSpeechRate(rate);
    await tts.setPitch(pitch);
    if (defaultTargetPlatform != TargetPlatform.android) return;

    final rawVoices = await tts.getVoices;
    if (rawVoices is! List) return;

    final targetPrefix = locale.toLowerCase();
    Map<String, String>? best;
    Map<String, String>? fallback;

    for (final v in rawVoices) {
      if (v is! Map) continue;
      final loc = (v['locale']?.toString() ?? '')
          .toLowerCase()
          .replaceAll('_', '-');
      if (!loc.startsWith(targetPrefix)) continue;

      final name = (v['name']?.toString() ?? '').toLowerCase();
      final candidate = {
        'name': v['name'].toString(),
        'locale': v['locale'].toString(),
      };
      fallback ??= candidate;

      // Google Android TTS voice naming conventions:
      // en-GB male: gbb, gbd, rjs / female: gba, gbc, gbf, gbg, fis
      // en-IN male: inb, ind, ene, eah / female: ina, inc, ena, enc
      final looksMale =
          name.contains('male') ||
          name.contains('gbb') ||
          name.contains('gbd') ||
          name.contains('rjs') ||
          name.contains('inb') ||
          name.contains('ind') ||
          name.contains('ene') ||
          name.contains('eah') ||
          name.contains('daniel') ||
          name.contains('arthur') ||
          name.contains('rishi');
      final looksFemale =
          name.contains('female') ||
          name.contains('gba') ||
          name.contains('gbc') ||
          name.contains('gbf') ||
          name.contains('gbg') ||
          name.contains('fis') ||
          name.contains('ina') ||
          name.contains('inc') ||
          name.contains('ena') ||
          name.contains('enc');

      if (!wantFemale && looksMale) {
        best = candidate;
        break;
      }
      if (wantFemale && looksFemale) {
        best = candidate;
        break;
      }
    }

    final chosen = best ?? fallback;
    if (chosen != null) {
      await tts.setVoice(chosen);
    }
  } catch (_) {}
}
