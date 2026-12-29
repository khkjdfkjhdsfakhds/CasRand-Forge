import 'package:flutter/material.dart';
import 'package:nai_casrand/ui/config_page/view_models/config_page_viewmodel.dart';
import 'package:nai_casrand/ui/config_page/widgets/prompt_scheme_list_view.dart';

class ConfigPageView extends StatelessWidget {
  final ConfigPageViewmodel viewmodel;

  const ConfigPageView({super.key, required this.viewmodel});

  @override
  Widget build(BuildContext context) {
    return PromptSchemeListView(viewmodel: viewmodel);
  }
}
