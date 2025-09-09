// tool/gen_flutter_arbs.dart
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;

/// ===== Defaults (override via CLI) =====
String flutterL10nDir = 'packages/flutter_localizations/lib/src/l10n';
List<String> domains = const ['material', 'cupertino', 'widgets']; // order matters
String sourceLocale = 'en';
int chunkSize = 100;
bool dryRun = false;

// Comma-separated allow/deny lists via CLI
List<String> onlyLocales = [];      // e.g. ['bo','ug','ps']
List<String> excludeLocales = [];   // e.g. ['gsw']

const googleTranslateApiKey = 'AIzaSyDDkbSKSQz5lZ4rMJw3616r4lf0t04XMeU';

void _req(bool cond, String msg) {
  if (!cond) {
    stderr.writeln(msg);
    exit(1);
  }
}

void _log(String s) => stdout.writeln(s);
void _warn(String s) => stderr.writeln('! $s');

bool _isMetaKey(String k) => k.startsWith('@') || k == '@@locale';

final _icuMsgRe = RegExp(
  r'{\s*\w+\s*,\s*(plural|select|selectordinal|number|date|time)\b',
  caseSensitive: false,
);
bool _looksLikeIcu(String s) => _icuMsgRe.hasMatch(s);

final _phRe = RegExp(r'\{(\w+)\}');
String _protect(String s, Map<String, String> out) {
  var i = 0;
  return s.replaceAllMapped(_phRe, (m) {
    final token = '__PH_${i}__';
    out[token] = '{${m.group(1)!}}';
    i++;
    return token;
  });
}
String _restore(String s, Map<String, String> mapIn) {
  var out = s;
  mapIn.forEach((k, v) => out = out.replaceAll(k, v));
  return out;
}

/// Map UI/BCP-47-ish locale to Google target to avoid 400s.
String mapToGoogleTarget(String locale) {
  final l = locale.replaceAll('_', '-'); // normalize
  switch (l) {
  // Chinese variants
    case 'zh':
    case 'zh-hans':
    case 'zh-cn':
      return 'zh-CN';
    case 'zh-hant':
    case 'zh-tw':
      return 'zh-TW';

  // Language variants Google expects simplified codes for
    case 'nb':          return 'no'; // Bokmål -> Norwegian
    case 'fil':         return 'tl'; // Filipino -> Tagalog
    case 'sr-latn':     return 'sr'; // Serbian Latin -> Serbian
    case 'pt-br':       return 'pt'; // Google uses base 'pt' target; region ok on request side
    case 'pt-pt':       return 'pt';
    case 'fa-af':       return 'fa'; // Dari -> Persian
    case 'ms-arab':     return 'ms'; // Malay Arabic script -> Malay
    case 'pa-arab':     return 'pa'; // Punjabi Arabic script -> Punjabi

  // Unsupported variants → nearest supported
    case 'gsw':         return 'de'; // Swiss German -> German

  // Cantonese (try yue; if Google rejects, you may map to zh-TW)
    case 'yue':         return 'yue';

    default:
      return l;
  }
}

/// Legacy aliases → modern codes
String normalizeLocale(String locale) {
  switch (locale) {
    case 'iw': return 'he'; // Hebrew
    case 'in': return 'id'; // Indonesian
    case 'ji': return 'yi'; // Yiddish
    default:   return locale;
  }
}

/// Read a source ARB (English) for a given domain.
Future<Map<String, dynamic>> _readSourceArb(String domain) async {
  final path = '$flutterL10nDir/${domain}_${sourceLocale}.arb';
  final f = File(path);
  _req(f.existsSync(), 'Missing source ARB: $path');
  return json.decode(await f.readAsString()) as Map<String, dynamic>;
}

/// Google’s supported target language codes (lowercased).
Future<Set<String>> fetchSupportedTargets() async {
  final uri = Uri.parse(
      'https://translation.googleapis.com/language/translate/v2/languages?key=$googleTranslateApiKey&target=$sourceLocale');
  final resp = await http.get(uri);
  if (resp.statusCode != 200) {
    throw Exception('Failed to fetch languages: ${resp.body}');
  }
  final data = json.decode(resp.body) as Map<String, dynamic>;
  final langs = (data['data']['languages'] as List)
      .map((e) => (e['language'] as String))
      .map((s) => s.toLowerCase())
      .toSet();
  return langs;
}

Future<List<String>> translateBatch(List<String> texts, String target) async {
  final uri = Uri.parse(
      'https://translation.googleapis.com/language/translate/v2?key=$googleTranslateApiKey');

  final body = {
    'q': texts,
    'source': sourceLocale,
    'target': mapToGoogleTarget(target),
    'format': 'text',
  };

  final resp = await http.post(
    uri,
    headers: {'Content-Type': 'application/json; charset=utf-8'},
    body: json.encode(body),
  );

  if (resp.statusCode != 200) {
    throw Exception('Translate error ${resp.statusCode}: ${resp.body}');
  }

  final data = json.decode(resp.body) as Map<String, dynamic>;
  return (data['data']['translations'] as List)
      .map((e) => (e['translatedText'] as String))
      .map(_unescapeHtml)
      .toList();
}

String _unescapeHtml(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&#39;', "'")
    .replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

Future<void> _writeJson(String path, Map<String, dynamic> data) async {
  if (dryRun) {
    _log('• (dry-run) would write $path');
    return;
  }
  final enc = const JsonEncoder.withIndent('  ');
  await Directory(File(path).parent.path).create(recursive: true);
  await File(path).writeAsString('${enc.convert(data)}\n');
}

List<String> _parseCsv(String s) =>
    s.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

void _parseArgs(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    String next([String def = '']) => (i + 1 < args.length) ? args[++i] : def;

    switch (a) {
      case '--l10n-dir':
        flutterL10nDir = next(flutterL10nDir);
        break;
      case '--domains':
        domains = _parseCsv(next()).map((d) => d.trim().toLowerCase()).toList();
        break;
      case '--source':
        sourceLocale = next(sourceLocale);
        break;
      case '--only':
        onlyLocales = _parseCsv(next()).map((e) => e.toLowerCase()).toList();
        break;
      case '--exclude':
        excludeLocales = _parseCsv(next()).map((e) => e.toLowerCase()).toList();
        break;
      case '--chunk':
        chunkSize = int.tryParse(next()) ?? chunkSize;
        break;
      case '--dry-run':
        dryRun = true;
        break;
      case '--help':
      case '-h':
        stdout.writeln('''
Usage: dart run tool/gen_flutter_arbs.dart [options]

Options:
  --l10n-dir     Path to flutter_localizations l10n dir
                 (default: $flutterL10nDir)
  --domains      Comma-separated: material,cupertino,widgets
                 (default: ${domains.join(',')})
  --source       Source locale for input ARBs (default: $sourceLocale)
  --only         Comma-separated target locales (default: all Google targets)
  --exclude      Comma-separated locales to skip
  --chunk        Batch size per API call (default: $chunkSize)
  --dry-run      Do not write files
  --help, -h
Env:
  GOOGLE_TRANSLATE_API_KEY must be set
''');
        exit(0);
    }
  }
}

Future<void> _generateForDomain(
    String domain, {
      required Set<String> targetLocales,
    }) async {
  final src = await _readSourceArb(domain);
  final enStrings = <String, String>{};
  src.forEach((k, v) {
    if (!_isMetaKey(k) && v is String) enStrings[k] = v;
  });

  _log('— Domain: $domain  | strings: ${enStrings.length}');

  for (final raw in targetLocales) {
    final locale = normalizeLocale(raw);
    if (locale == sourceLocale) continue;

    try {
      final normalized = locale.replaceAll('-', '_');
      final outPath = '$flutterL10nDir/${domain}_$normalized.arb';

      Map<String, dynamic> existing = {};
      final outFile = File(outPath);
      if (outFile.existsSync()) {
        existing = json.decode(await outFile.readAsString())
        as Map<String, dynamic>;
      }

      final out = Map<String, dynamic>.from(src)..addAll(existing);
      out['@@locale'] = normalized;

      final todoKeys = <String>[];
      final protectedTexts = <String>[];
      final stashes = <Map<String, String>>[];

      enStrings.forEach((key, enValue) {
        final alreadyTranslated =
            out.containsKey(key) && (out[key] is String) && out[key] != enValue;

        if (alreadyTranslated) return;

        if (_looksLikeIcu(enValue)) {
          out[key] = out[key] ?? enValue; // leave ICU for human review
          return;
        }

        final stash = <String, String>{};
        final protected = _protect(enValue, stash);
        todoKeys.add(key);
        protectedTexts.add(protected);
        stashes.add(stash);
      });

      for (var i = 0; i < protectedTexts.length; i += chunkSize) {
        final chunk = protectedTexts.sublist(
          i,
          (i + chunkSize > protectedTexts.length)
              ? protectedTexts.length
              : i + chunkSize,
        );

        final translated = await translateBatch(chunk, locale);

        for (var j = 0; j < translated.length; j++) {
          final idx = i + j;
          final key = todoKeys[idx];
          final restored = _restore(translated[j], stashes[idx]);
          out[key] = restored;
        }
      }

      await _writeJson(outPath, out);
      _log('✓ wrote $outPath');
    } catch (e) {
      _warn('✗ $domain/$locale failed: $e');
    }
  }
}

Future<void> main(List<String> args) async {
  _parseArgs(args);

  _req(googleTranslateApiKey.isNotEmpty,
      'GOOGLE_TRANSLATE_API_KEY is not set in environment');

  // 1) Google targets
  Set<String> targets = await fetchSupportedTargets();

  // 2) Optional whitelist/blacklist
  if (onlyLocales.isNotEmpty) {
    targets = onlyLocales.map(normalizeLocale).toSet();
  }
  if (excludeLocales.isNotEmpty) {
    final ex = excludeLocales.map((e) => e.toLowerCase()).toSet();
    targets.removeWhere((t) => ex.contains(t.toLowerCase()));
  }

  // Lowercase language code part; keep scripts/regions as given by caller.
  final targetLocales = targets.toList()..sort();
  _log('Targets: ${targetLocales.length} locales');

  // 3) Generate for each domain
  for (final d in domains) {
    await _generateForDomain(d, targetLocales: targets);
  }

  _log('All done. Next, from the Flutter repo root run:');
  _log('  dart dev/tools/localization/bin/gen_missing_localizations.dart');
  _log('  dart dev/tools/localization/bin/gen_localizations.dart --overwrite');
}
