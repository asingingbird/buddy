// The owner's answers of 2026-11-25 (twenty-first-review page) on the
// public texts: DOC-Y19 A, DOC-Y20 A, DOC-Y22 A and DOC-Y24 A.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('DOC-Y19 A: the zh texts use the app\'s names and drop 也', () {
    final zh = jsonDecode(_read('lib/l10n/app_zh.arb')) as Map<String, dynamic>;
    // Its 顶栏 is 顶部栏 since the owner's XC-72.8 A (2026-11-28).
    expect(zh['callModelsFreeTalk'], '自由对话使用顶部栏中的模型和选项，不做任何检查。这里的模型用于教学难度。');
    expect(_read('website/content/zh/settings/index.md'), contains('“发现”上方'));
    expect(
      _read('website/content/zh/settings/index.md'),
      isNot(contains('“工具”上方')),
    );
    expect(_read('website/content/zh/settings/backup.md'), contains('参考图或蒙版'));
    expect(
      _read('website/content/zh/settings/backup.md'),
      isNot(contains('遮罩')),
    );
  });

  test('DOC-Y20 A: no build-status notes on the public pages or the policy, '
      'the facts under them kept', () {
    for (final path in [
      'PRIVACY.md',
      'website/content/en/privacy.md',
      'website/content/en/settings/index.md',
      'website/content/en/settings/backup.md',
    ]) {
      final text = _read(path);
      expect(text, isNot(contains('verification')), reason: path);
      expect(text, isNot(contains('this redesign')), reason: path);
      // DOC-Z07 A (owner, 2026-11-27): nor the policy's and the privacy
      // pages' "the encrypted BDY3 format is unchanged".
      expect(
        text.replaceAll(RegExp(r'\s+'), ' '),
        isNot(contains('format is unchanged')),
        reason: path,
      );
    }
    for (final path in [
      'website/content/zh/privacy.md',
      'website/content/zh/settings/index.md',
      'website/content/zh/settings/backup.md',
    ]) {
      final text = _read(path);
      expect(text, isNot(contains('真机验证')), reason: path);
      expect(text, isNot(contains('核验')), reason: path);
      expect(text, isNot(contains('此次改版')), reason: path);
      expect(text, isNot(contains('此改动')), reason: path);
      expect(text, isNot(contains('格式不变')), reason: path);
    }
    expect(_read('PRIVACY.md'), contains('Older OS backups are not erased.'));
    expect(_read('website/content/zh/privacy.md'), contains('旧的系统备份不会被清除。'));
    expect(
      _read('website/content/en/settings/backup.md'),
      contains('the encrypted format is the same for every BDY3 backup'),
    );
  });

  test('DOC-Y22 A: the MCP rows name Call\'s Free talk', () {
    for (final path in ['PRIVACY.md', 'website/content/en/privacy.md']) {
      expect(
        _read(path),
        contains('for a chat, Workshop or Call Free talk message that uses it'),
        reason: path,
      );
    }
    expect(
      _read('website/content/zh/privacy.md'),
      contains('以及聊天、工坊或通话的自由对话中使用它的消息'),
    );
  });

  test('DOC-Y20 and DOC-Y22: the policy\'s date moved with them', () {
    // The day they were made, or later (Check for updates, 2026-11-26).
    final updated = RegExp(
      r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
      multiLine: true,
    ).firstMatch(_read('PRIVACY.md'));
    expect(
      DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 25)),
      isFalse,
    );
  });

  test('LICENSE is Apache-2.0', () {
    final license = _read('LICENSE');
    expect(license, contains('Apache License'));
    expect(license, contains('Version 2.0, January 2004'));
  });
}
