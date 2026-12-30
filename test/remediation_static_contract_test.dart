import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('English and Chinese localization resources expose identical keys', () {
    final englishRaw = File('assets/l10n/en.json').readAsStringSync();
    final chineseRaw = File('assets/l10n/zh-CN.json').readAsStringSync();
    expect(englishRaw, isNot(contains('\r')));
    expect(chineseRaw, isNot(contains('\r')));

    final english = jsonDecode(englishRaw) as Map<String, dynamic>;
    final chinese = jsonDecode(chineseRaw) as Map<String, dynamic>;

    expect(english.keys.toSet().difference(chinese.keys.toSet()), isEmpty);
    expect(chinese.keys.toSet().difference(english.keys.toSet()), isEmpty);
  });

  test('reviewed interface labels and Vibe feedback use localization keys', () {
    final sources = [
      'lib/ui/settings_page/widgets/settings_page_view.dart',
      'lib/ui/parameters_config/widgets/parameters_conifg_view.dart',
      'lib/ui/prompt_tab/widgets/prompt_tab_view.dart',
      'lib/ui/vibe_config/widgets/vibe_config_view.dart',
      'lib/ui/vibe_config_v4/viewmodels/vibe_config_v4_list_viewmodel.dart',
    ].map((path) => File(path).readAsStringSync()).join('\n');

    for (final literal in [
      "Text('Language')",
      "Text('Select language...')",
      "Text('Legacy Prompt Conditioning Mode')",
      "'Character \${index + 1}'",
      "'Could not add Vibe reference: \$error'",
      "Text('Strength')",
      "Text('Information Extracted')",
      "tooltip: 'Edit'",
      "tooltip: 'Delete'",
    ]) {
      expect(sources, isNot(contains(literal)), reason: literal);
    }
  });

  test('production networking never accepts an invalid TLS certificate', () {
    final apiService =
        File('lib/data/services/api_service.dart').readAsStringSync();

    expect(apiService, isNot(contains('badCertificateCallback')));
  });

  test('release metadata agrees on 1.0.7+169 (v1.07)', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.0.7+169'),
    );

    final macosWorkflow =
        File('.github/workflows/macos.yml').readAsStringSync();
    expect(
      macosWorkflow,
      contains('ASSET_NAME: NAI-CasRand-Forge-v1.07-macOS-universal.dmg'),
    );
    expect(
      macosWorkflow,
      contains(
        r'''Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")" = "1.0.7"''',
      ),
    );
    expect(
      macosWorkflow,
      contains(
        r'''Print :CFBundleVersion' "$APP_PATH/Contents/Info.plist")" = "169"''',
      ),
    );
    expect(
      macosWorkflow,
      contains('-volname "NAI CasRand Forge 1.07"'),
    );

    final windowsWorkflow =
        File('.github/workflows/windows.yml').readAsStringSync();
    expect(
      windowsWorkflow,
      contains('ASSET_NAME: NAI-CasRand-Forge-v1.07-Windows-x64.zip'),
    );
    expect(
      windowsWorkflow,
      contains(r'$version.FileVersion -ne "1.0.7+169"'),
    );
    expect(
      windowsWorkflow,
      contains(r'$version.ProductVersion -ne "1.0.7+169"'),
    );

    final androidWorkflow =
        File('.github/workflows/android.yml').readAsStringSync();
    expect(
      androidWorkflow,
      contains('ASSET_NAME: NAI-CasRand-Forge-v1.07-Android.apk'),
    );
    expect(
      androidWorkflow,
      contains("versionCode='169' versionName='1.0.7'"),
    );

    final iosWorkflow = File('.github/workflows/ios.yml').readAsStringSync();
    expect(
      iosWorkflow,
      contains('ASSET_NAME: NAI-CasRand-Forge-v1.07-iOS-unsigned.ipa'),
    );
    expect(
      iosWorkflow,
      contains(
        r'''Print :CFBundleShortVersionString' "$APP_PATH/Info.plist")" = "1.0.7"''',
      ),
    );
    expect(
      iosWorkflow,
      contains(
        r'''Print :CFBundleVersion' "$APP_PATH/Info.plist")" = "169"''',
      ),
    );

    final windowsArm64Script =
        File('tool/build_windows_arm64.ps1').readAsStringSync();
    expect(
      windowsArm64Script,
      contains(
        r"$version = (Get-Content 'pubspec.yaml' | Select-String '^version: (.+)$').Matches[0].Groups[1].Value",
      ),
    );
    expect(
      windowsArm64Script,
      contains(
        r"$parts = $version.Split('+')[0].Split('.')",
      ),
    );
    expect(
      windowsArm64Script,
      contains(r'$tag = "v$($parts[0]).$($parts[1])$($parts[2])"'),
    );
    expect(
      windowsArm64Script,
      contains(r'NAI-CasRand-Forge-$tag-Z-Windows-arm64.zip'),
    );
  });

  test('Web workflow targets forge-main and deploys complete decoded output',
      () {
    final workflow = File('.github/workflows/web.yml').readAsStringSync();

    expect(workflow, contains('branches: [ "forge-main" ]'));
    expect(
      workflow,
      contains('printf \'%s\' "\${{ secrets.SECRETS_JSON_CONTENT }}" | '
          'base64 --decode > secrets.json'),
    );
    expect(workflow, contains('git add --all'));
    expect(workflow, contains('git diff --cached --quiet || git commit'));
  });
}
