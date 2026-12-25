import 'package:flutter/material.dart';

import '../../widgets/settings_group.dart';
import 'settings_page.dart';

/// The keys that pictures are made with.
class AiPage extends StatelessWidget {
  const AiPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'AI generation',
    children: (context, provider, config) => [
      SettingsGroup(
        children: [
          for (final (name, value, key) in [
            ('OpenAI API key', config.openaiApiKey, 'openai_api_key'),
            ('Google Gemini API key', config.googleApiKey, 'google_api_key'),
          ])
            SettingRow(
              name,
              value.isEmpty ? 'Not set' : '\u2022' * 8,
              onTap: () => editText(context, provider, name, value, key),
            ),
        ],
      ),
    ],
  );
}
