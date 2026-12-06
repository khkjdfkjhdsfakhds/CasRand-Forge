import 'dart:convert';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Load the real locale before entering a widget test's fake clock.
/// Flutter decodes assets of 50 KiB or more in a background isolate.
class TestLocaleAssetLoader extends AssetLoader {
  const TestLocaleAssetLoader._(this._translations);

  final Map<String, dynamic> _translations;

  static Future<TestLocaleAssetLoader> english() async {
    final json = await rootBundle.loadString('assets/l10n/en.json');
    return TestLocaleAssetLoader._(jsonDecode(json) as Map<String, dynamic>);
  }

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async =>
      _translations;
}
