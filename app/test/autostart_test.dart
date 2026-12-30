@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/autostart_io.dart';

void main() {
  test(
    'LinuxAutostart inicia desactivado, crea .desktop y lo elimina al apagar',
    () async {
      final temp = await Directory.systemTemp.createTemp('remoto_autostart_');
      addTearDown(() => temp.delete(recursive: true));

      final autostart = LinuxAutostart(
        autostartDir: temp.path,
        executablePath: '/opt/remoto/remoto',
      );

      expect(await autostart.isEnabled(), isFalse);
      expect(autostart.desktopFile.existsSync(), isFalse);

      await autostart.setEnabled(true);
      expect(await autostart.isEnabled(), isTrue);
      final content = await autostart.desktopFile.readAsString();
      expect(content, contains('Name=Remoto'));
      expect(content, contains('Exec="/opt/remoto/remoto"'));
      expect(content, contains('X-GNOME-Autostart-enabled=true'));

      await autostart.setEnabled(false);
      expect(await autostart.isEnabled(), isFalse);
      expect(autostart.desktopFile.existsSync(), isFalse);

      // Desactivar de nuevo cuando ya no existe no falla.
      await autostart.setEnabled(false);
      expect(await autostart.isEnabled(), isFalse);
    },
  );
}
