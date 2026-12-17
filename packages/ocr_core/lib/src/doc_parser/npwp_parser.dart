/// Parser untuk kartu NPWP.
///
/// Mendukung dua format umum:
/// - NPWP lama: 15 digit dengan format `xx.xxx.xxx.x-xxx.xxx`
/// - NPWP baru (NIK sebagai NPWP): 16 digit tanpa titik/strip
///
/// Output sengaja flat (`{npwp: "...", name: "..."}`) supaya sama dengan
/// format `KtpParser.parseToJson()` / `OcrResult.data.fields`.
class NpwpFields {
  final String? npwp;
  final String? name;
  final String? address;
  final String? kpp;
  final String? nik;
  final String? registeredDate;

  const NpwpFields({
    this.npwp,
    this.name,
    this.address,
    this.kpp,
    this.nik,
    this.registeredDate,
  });

  Map<String, String> toJson() {
    final result = <String, String>{};
    void add(String key, String? value) {
      if (value != null && value.isNotEmpty) result[key] = value;
    }

    add('npwp', npwp);
    add('name', name);
    add('address', address);
    add('kpp', kpp);
    add('nik', nik);
    add('registeredDate', registeredDate);
    return result;
  }
}

class NpwpParser {
  /// Pola NPWP 15 digit yang sudah diformat maupun tanpa pemisah.
  static final _npwp15 = RegExp(r'\b\d{2}[.\s-]?\d{3}[.\s-]?\d{3}[.\s-]?\d[.\s-]?\d{3}[.\s-]?\d{3}\b');

  /// NPWP baru = NIK 16 digit.
  static final _npwp16 = RegExp(r'\b\d{16}\b');

  static final _labels = <String, RegExp>{
    'npwp': RegExp(r'\b(?:NPWP|NOMOR\s+POKOK\s+WAJIB\s+PAJAK)\s*[:.\-]?\s*'),
    'name': RegExp(r'\b(?:NAMA|NAMA\s+WAJIB\s+PAJAK)\s*[:.\-]?\s*'),
    'address': RegExp(r'\bALAMAT\s*[:.\-]?\s*'),
    'kpp': RegExp(r'\b(?:KPP|KANTOR\s+PELAYANAN\s+PAJAK\s+PRATAMA)\s*[:.\-]?\s*'),
    'nik': RegExp(r'\bNIK\s*[:.\-]?\s*'),
    'registeredDate': RegExp(r'\b(?:TGL\.?\s*TERDAFTAR|TANGGAL\s*TERDAFTAR|TERDAFTAR)\s*[:.\-]?\s*'),
  };

  /// Urutan label penting untuk menentukan akhir field alamat multi-baris.
  static const _labelOrder = ['npwp', 'name', 'address', 'kpp', 'nik', 'registeredDate'];

  static NpwpFields parse(String rawText) {
    final lines = rawText
        .split('\n')
        .map((line) => line.trim().toUpperCase())
        .toList(growable: false);

    final labelLine = <String, int>{};
    final sameLine = <String, String>{};

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) continue;

      final matches = <(String, int, int)>[];
      for (final key in _labelOrder) {
        if (labelLine.containsKey(key)) continue;
        final match = _labels[key]!.firstMatch(line);
        if (match != null) matches.add((key, match.start, match.end));
      }
      if (matches.isEmpty) continue;

      matches.sort((a, b) => a.$2.compareTo(b.$2));
      for (var m = 0; m < matches.length; m++) {
        final (key, _, end) = matches[m];
        final valueEnd = m + 1 < matches.length ? matches[m + 1].$2 : line.length;
        labelLine[key] = i;
        final remainder = line.substring(end, valueEnd).trim();
        if (remainder.isNotEmpty) sameLine[key] = remainder;
      }
    }

    String? valueOf(String key) {
      final inline = sameLine[key];
      if (inline != null) return inline;
      final idx = labelLine[key];
      if (idx == null) return null;
      for (var j = idx + 1; j < lines.length; j++) {
        if (lines[j].isEmpty) continue;
        if (_matchesAnyLabel(lines[j])) return null;
        return lines[j];
      }
      return null;
    }

    // Alamat bisa lebih dari satu baris — gabungkan sampai label berikutnya.
    String? address = sameLine['address'];
    final addressIdx = labelLine['address'];
    if (addressIdx != null) {
      final next = _nextLabelLineAfter(addressIdx, labelLine);
      final endIdx = next ?? lines.length;
      final extra = <String>[];
      for (var i = addressIdx + 1; i < endIdx; i++) {
        if (lines[i].isNotEmpty) extra.add(lines[i]);
      }
      if (extra.isNotEmpty) {
        address = [if (address != null && address.isNotEmpty) address, ...extra].join(' ');
      }
    }

    final rawNpwp = valueOf('npwp');
    final fullText = lines.join('\n');
    final nik = _normalizeDigits(valueOf('nik'));

    final npwp = _normalizeNpwp(rawNpwp) ??
        _normalizeNpwp(fullText) ??
        (nik != null && nik.length == 16 ? nik : null);

    var name = _clean(valueOf('name'));
    var resolvedAddress = _clean(address);
    final kpp = _clean(valueOf('kpp'));
    final registeredDate = _normalizeDate(valueOf('registeredDate')) ?? _normalizeDate(fullText);

    // Fallback heuristik untuk layout NPWP tanpa label NAMA/ALAMAT (umum pada
    // kartu NPWP lama: baris nama lalu NIK lalu alamat).
    if (name == null || resolvedAddress == null) {
      final npwpLineIdx = labelLine['npwp'] ?? _indexOfNpwpLine(lines);
      final nikLineIdx = labelLine['nik'] ?? _indexOfNikLine(lines);

      if (name == null) {
        final start = (npwpLineIdx ?? -1) + 1;
        for (var i = start; i < lines.length; i++) {
          if (nikLineIdx != null && i >= nikLineIdx) break;
          final l = lines[i];
          if (l.isEmpty || _isHeaderNoise(l) || _matchesAnyLabel(l)) continue;
          if (_isNpwpValueLine(l) || _isNikOnlyLine(l)) continue;
          if (_isMetaStopLine(l)) continue;
          // Nama bisa mengandung kata seperti "DESA", jadi jangan pakai
          // looksLikeAddressLine secara ketat; cukup hindari baris yang jelas alamat.
          if (_looksLikeStrongAddressLine(l)) continue;
          name = _clean(l);
          break;
        }
      }

      if (resolvedAddress == null) {
        final nameIdx = name == null ? -1 : lines.indexWhere((l) => _clean(l) == name);
        final start = nameIdx >= 0 ? nameIdx + 1 : ((nikLineIdx ?? npwpLineIdx ?? -1) + 1);
        final addrLines = <String>[];
        for (var i = start; i < lines.length; i++) {
          final l = lines[i];
          if (l.isEmpty || _isHeaderNoise(l)) continue;
          if (_matchesAnyLabel(l) || _isMetaStopLine(l)) {
            if (addrLines.isEmpty) continue;
            break;
          }
          if (_isNpwpValueLine(l) || _isNikOnlyLine(l)) continue;
          if (name != null && _clean(l) == name) continue;
          if (addrLines.isEmpty && !_looksLikeAddressLine(l) && !_looksLikeStrongAddressLine(l)) continue;
          // Buang sufiks noise OCR pada baris alamat terakhir (mis. "DOL TEMDAPTAR").
          final cleanedLine = _stripTrailingMetaNoise(l);
          if (cleanedLine.isNotEmpty) addrLines.add(cleanedLine);
          if (_containsMetaNoise(l)) break;
        }
        if (addrLines.isNotEmpty) resolvedAddress = _clean(addrLines.join(' '));
      }
    }

    return NpwpFields(
      npwp: npwp,
      name: name,
      address: resolvedAddress,
      kpp: kpp,
      nik: nik,
      registeredDate: registeredDate,
    );
  }

  static Map<String, String> parseToJson(String rawText) => parse(rawText).toJson();

  static bool _matchesAnyLabel(String line) =>
      _labels.values.any((pattern) => pattern.hasMatch(line));

  static int? _nextLabelLineAfter(int after, Map<String, int> labels) {
    int? next;
    for (final entry in labels.entries) {
      if (entry.value <= after) continue;
      if (next == null || entry.value < next) next = entry.value;
    }
    return next;
  }

  static String? _clean(String? value) {
    if (value == null) return null;
    final cleaned = value.replaceAll(RegExp(r'^[:.\-\s]+|[:.\-\s]+$'), '');
    return cleaned.isEmpty ? null : cleaned;
  }

  static int? _indexOfNpwpLine(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      if (_labels['npwp']!.hasMatch(lines[i]) || _npwp15.hasMatch(lines[i])) return i;
    }
    return null;
  }

  static int? _indexOfNikLine(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      if (_labels['nik']!.hasMatch(lines[i])) return i;
    }
    return null;
  }

  static bool _isHeaderNoise(String line) =>
      line.contains('KEMENTERIAN KEUANGAN') ||
      line.contains('DIREKTORAT JENDERAL PAJAK') ||
      line.contains('DIREKTORAT JENDERAL');

  static bool _isNpwpValueLine(String line) => _npwp15.hasMatch(line);

  static bool _isNikOnlyLine(String line) {
    final digits = line.replaceAll(RegExp(r'\D'), '');
    return digits.length == 16 && (digits.contains(RegExp(r'\d{16}')));
  }

  static bool _looksLikeAddressLine(String line) {
    return RegExp(r'\b(JL|JALAN|RT|RW|NO|NOMOR|BLOK|KEL|KEC|KAB|KOTA|DESA|DUSUN|LR|GANG|GG)\b')
            .hasMatch(line) ||
        RegExp(r'\b\d+\b').hasMatch(line);
  }

  /// Alamat "kuat" (jalan/nomor) untuk membedakan dari nama badan usaha
  /// yang kebetulan mengandung kata wilayah seperti "DESA".
  static bool _looksLikeStrongAddressLine(String line) {
    return RegExp(r'\b(JL|JALAN|RT|RW|NO|NOMOR|BLOK|LR|GANG|GG)\b').hasMatch(line) ||
        RegExp(r'\b\d+\b').hasMatch(line);
  }

  static bool _isMetaStopLine(String line) {
    final compact = line.replaceAll(RegExp(r'[^A-Z]'), '');
    return (compact.contains('TERDAFTAR') || compact.contains('TEMDAPTAR') || compact.contains('TGLTERDAFTAR')) ||
        compact.contains('TANGGALTERDAFTAR') ||
        line.contains('KPP');
  }

  static bool _containsMetaNoise(String line) {
    final compact = line.replaceAll(RegExp(r'[^A-Z]'), '');
    return compact.contains('TERDAFTAR') || compact.contains('TEMDAPTAR') || compact.contains('TANGGALTERDAFTAR');
  }

  static String _stripTrailingMetaNoise(String line) {
    // Potong noise tanggal-terdaftar yang sering nempel/typo di akhir baris.
    final cleaned = line
        .replaceAll(RegExp(r'\b(DOL\s+)?T?E?M?D?A?PTAR.*$'), '')
        .replaceAll(RegExp(r'\bTANGGAL\s+TERDAFTAR.*$'), '')
        .replaceAll(RegExp(r'\bTERDAFTAR.*$'), '')
        .trim();
    return cleaned;
  }

  static String? _normalizeDigits(String? value) {
    if (value == null) return null;
    final digits = value.replaceAll(RegExp(r'\D'), '');
    return digits.isEmpty ? null : digits;
  }

  static String? _normalizeNpwp(String? value) {
    if (value == null) return null;
    final m15 = _npwp15.firstMatch(value.toUpperCase());
    if (m15 != null) {
      final digits = m15.group(0)!.replaceAll(RegExp(r'\D'), '');
      if (digits.length == 15) {
        return '${digits.substring(0, 2)}.${digits.substring(2, 5)}.${digits.substring(5, 8)}.${digits[8]}-${digits.substring(9, 12)}.${digits.substring(12, 15)}';
      }
    }
    final m16 = _npwp16.firstMatch(value.toUpperCase());
    return m16?.group(0);
  }

  static String? _normalizeDate(String? value) {
    if (value == null) return null;
    final m = RegExp(r'\b(\d{1,2})[\-/\.](\d{1,2})[\-/\.](\d{2,4})\b')
        .firstMatch(value);
    if (m == null) return null;
    final d = m.group(1)!.padLeft(2, '0');
    final mo = m.group(2)!.padLeft(2, '0');
    var y = m.group(3)!;
    if (y.length == 2) y = '20$y';
    return '$d-$mo-$y';
  }
}
