import 'package:material_ui/material_ui.dart';

/// The app icon's colours: an amber pocket on navy.
const brandAmber = Color(0xFFF2B84B);
const brandNavy = Color(0xFF0F2A3A);

/// Light, dark or as the phone, as chosen in the settings.
final appearance = ValueNotifier(ThemeMode.system);

ThemeData appTheme(Brightness brightness) => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2E6F95), brightness: brightness),
      useMaterial3: true,
      // Android's preview of going back would go past the lock: see BackGuard.
      pageTransitionsTheme: PageTransitionsTheme(builders: {
        ...const PageTransitionsTheme().builders,
        TargetPlatform.android: const FadeForwardsPageTransitionsBuilder(),
      }),
    );
