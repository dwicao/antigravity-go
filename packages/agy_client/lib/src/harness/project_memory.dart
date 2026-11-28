import 'dart:io';

/// Persistent cross-session project memory stored at `<workspace>/.agy/memory/MEMORY.md`.
///
/// Keeps a compact, deduplicated bullet list of conventions, build commands,
/// and environment notes that is safely injected into agent turns within a
/// strict character budget.
class ProjectMemoryStore {
  const ProjectMemoryStore._();

  static const String relativePath = '.agy/memory/MEMORY.md';
  static const int defaultMaxPromptChars = 3500;
  static const int defaultMaxEntries = 100;

  static String memoryFilePath(String workspacePath) {
    final trimmed = workspacePath.trim();
    if (trimmed.isEmpty) return '';
    final clean = trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    return '$clean/$relativePath';
  }

  static Future<String> loadRaw(String workspacePath) async {
    final path = memoryFilePath(workspacePath);
    if (path.isEmpty) return '';
    try {
      final file = File(path);
      if (!await file.exists()) return '';
      return (await file.readAsString()).trim();
    } catch (_) {
      return '';
    }
  }

  static Future<String> loadForPrompt(
    String workspacePath, {
    int maxChars = defaultMaxPromptChars,
  }) async {
    final raw = await loadRaw(workspacePath);
    if (raw.isEmpty) return '';
    final bounded = raw.length > maxChars
        ? '${raw.substring(0, maxChars)}\n...[memory truncated]'
        : raw;
    return '<project_memory path="$relativePath">\n$bounded\n</project_memory>';
  }

  static Future<({bool added, String path, int totalEntries})> appendNote(
    String workspacePath,
    String note, {
    int maxEntries = defaultMaxEntries,
  }) async {
    final cleanNote = note.trim().replaceAll(RegExp(r'\s+'), ' ');
    final path = memoryFilePath(workspacePath);
    if (path.isEmpty || cleanNote.isEmpty) {
      return (added: false, path: path, totalEntries: 0);
    }

    final file = File(path);
    await file.parent.create(recursive: true);

    final existingLines = <String>[];
    if (await file.exists()) {
      final raw = await file.readAsString();
      for (final line in raw.split('\n')) {
        final t = line.trim();
        if (t.isEmpty || t.startsWith('#')) continue;
        existingLines.add(t);
      }
    }

    String normalizeBullet(String s) {
      return s
          .replaceFirst(RegExp(r'^[-*]\s*'), '')
          .trim()
          .toLowerCase();
    }

    final normNew = normalizeBullet(cleanNote);
    final alreadyExists =
        existingLines.any((l) => normalizeBullet(l) == normNew);
    if (alreadyExists) {
      return (
        added: false,
        path: path,
        totalEntries: existingLines.length,
      );
    }

    final entryLine =
        cleanNote.startsWith('- ') || cleanNote.startsWith('* ')
            ? cleanNote
            : '- $cleanNote';
    final nextEntries = [...existingLines, entryLine];
    final trimmedEntries = nextEntries.length > maxEntries
        ? nextEntries.sublist(nextEntries.length - maxEntries)
        : nextEntries;

    final out = StringBuffer('# Project Memory\n\n');
    for (final e in trimmedEntries) {
      out.writeln(e);
    }
    await file.writeAsString(out.toString());
    return (
      added: true,
      path: path,
      totalEntries: trimmedEntries.length,
    );
  }

  static Future<bool> clear(String workspacePath) async {
    final path = memoryFilePath(workspacePath);
    if (path.isEmpty) return false;
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}
