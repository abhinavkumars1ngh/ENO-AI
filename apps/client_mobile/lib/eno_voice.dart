import 'package:flutter_tts/flutter_tts.dart';

/// Shared TTS voice selector for both iOS and Android:
/// - Lewis: British male voice (en-GB)
/// - Lucy: British female voice (en-GB)
Future<void> configureEnoVoice(
  FlutterTts tts, {
  required String persona,
  String? savedAssistVoice,
}) async {
  final p = persona.trim().toLowerCase();
  final bool wantFemale =
      p.startsWith('lucy') ||
      (p.isEmpty && savedAssistVoice == 'lucy');

  const locale = 'en-GB';
  final rate = wantFemale ? 0.50 : 0.48;
  final pitch = wantFemale ? 1.02 : 0.94;

  try {
    await tts.setLanguage(locale);
    await tts.setSpeechRate(rate);
    await tts.setPitch(pitch);

    final rawVoices = await tts.getVoices;
    if (rawVoices is! List) return;

    Map<String, String>? best;
    Map<String, String>? fallback;

    for (final v in rawVoices) {
      if (v is! Map) continue;
      final loc = (v['locale']?.toString() ?? '')
          .toLowerCase()
          .replaceAll('_', '-');
      if (!loc.startsWith('en-gb')) continue;

      final name = (v['name']?.toString() ?? '').toLowerCase();
      final candidate = {
        'name': v['name'].toString(),
        'locale': v['locale'].toString(),
      };
      fallback ??= candidate;

      // Android Google TTS + iOS AVSpeechSynthesizer British voices:
      // Male: gbb, gbd, rjs, daniel, arthur, oliver
      // Female: gba, gbc, gbf, gbg, fis, serena, martha, kate, stephanie
      final looksMale =
          name.contains('male') ||
          name.contains('gbb') ||
          name.contains('gbd') ||
          name.contains('rjs') ||
          name.contains('daniel') ||
          name.contains('arthur') ||
          name.contains('oliver');
      final looksFemale =
          name.contains('female') ||
          name.contains('gba') ||
          name.contains('gbc') ||
          name.contains('gbf') ||
          name.contains('gbg') ||
          name.contains('fis') ||
          name.contains('serena') ||
          name.contains('martha') ||
          name.contains('kate') ||
          name.contains('stephanie');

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
