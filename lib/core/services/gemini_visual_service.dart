import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Gemini sugeneruoto ekrano specifikacija.
class QortVisualSpec {
  final String title;
  final String subtitle;
  final String mode;
  final String accentHex;
  final List<QortVisualSection> sections;
  final String? imagePrompt;

  const QortVisualSpec({
    required this.title,
    required this.subtitle,
    required this.mode,
    required this.accentHex,
    required this.sections,
    this.imagePrompt,
  });

  factory QortVisualSpec.fromJson(Map<String, dynamic> json) {
    final sectionsRaw = json['sections'];
    final sections = sectionsRaw is List
        ? sectionsRaw
            .whereType<Map>()
            .map((e) => QortVisualSection.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <QortVisualSection>[];

    return QortVisualSpec(
      title: json['title']?.toString() ?? 'QORT Ekranas',
      subtitle: json['subtitle']?.toString() ?? '',
      mode: json['mode']?.toString() ?? 'competition',
      accentHex: json['accent_hex']?.toString() ?? '#3B82F6',
      sections: sections,
      imagePrompt: json['image_prompt']?.toString(),
    );
  }
}

class QortVisualSection {
  final String label;
  final String body;
  final String iconHint;

  const QortVisualSection({
    required this.label,
    required this.body,
    required this.iconHint,
  });

  factory QortVisualSection.fromJson(Map<String, dynamic> json) {
    return QortVisualSection(
      label: json['label']?.toString() ?? 'Sekcija',
      body: json['body']?.toString() ?? '',
      iconHint: json['icon_hint']?.toString() ?? 'trophy',
    );
  }
}

class GeminiVisualResult {
  final bool ok;
  final String message;
  final QortVisualSpec? spec;
  final Uint8List? imageBytes;

  const GeminiVisualResult({
    required this.ok,
    required this.message,
    this.spec,
    this.imageBytes,
  });
}

/// AI ekranų generavimas. Gemini kviečiamas per Supabase edge funkciją
/// `gemini-visual-spec` — API raktas laikomas tik serveryje.
class GeminiVisualService {
  GeminiVisualService._();

  static const _functionName = 'gemini-visual-spec';

  static Future<GeminiVisualResult> generateScreenSpec(String userPrompt) async {
    try {
      final response = await Supabase.instance.client.functions.invoke(
        _functionName,
        body: {'prompt': userPrompt},
      );

      final data = response.data;
      if (data is! Map || data['spec'] is! Map) {
        return GeminiVisualResult(
          ok: false,
          message: _errorFrom(data) ?? 'Nepavyko sugeneruoti.',
        );
      }

      final model = data['model']?.toString();
      final usedFallback = model != null && model != 'gemini-2.5-flash';
      return GeminiVisualResult(
        ok: true,
        message: usedFallback
            ? 'Sugeneruota ($model).'
            : 'Ekrano vizualas sugeneruotas.',
        spec: QortVisualSpec.fromJson(
          Map<String, dynamic>.from(data['spec'] as Map),
        ),
      );
    } on FunctionException catch (e) {
      debugPrint('$_functionName: ${e.status} ${e.details}');
      return GeminiVisualResult(
        ok: false,
        message: _errorFrom(e.details) ??
            (e.status == 403
                ? 'AI studija prieinama tik super administratoriams.'
                : 'Nepavyko sugeneruoti (${e.status}).'),
      );
    } catch (e) {
      debugPrint('$_functionName: $e');
      return GeminiVisualResult(ok: false, message: 'Nepavyko sugeneruoti. $e');
    }
  }

  static Future<GeminiVisualResult> generateHeroImage(String imagePrompt) async {
    return const GeminiVisualResult(
      ok: false,
      message: 'Hero vaizdų generavimas laikinai išjungtas — naudokite spec preview.',
    );
  }

  static String? _errorFrom(Object? data) {
    if (data is Map && data['error'] != null) return data['error'].toString();
    return null;
  }
}
