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

  Future<LinuxAutostart> enabled(String executable) async {
    final temp = await Directory.systemTemp.createTemp('remoto_autostart_');
    addTearDown(() => temp.delete(recursive: true));
    final a = LinuxAutostart(
      autostartDir: temp.path,
      executablePath: executable,
    );
    await a.setEnabled(true);
    return a;
  }

  test('escapa los signos especiales de la ruta', () async {
    final a = await enabled(r'/home/a b/100% $x "y" `z` \w/remoto');
    expect(
      await a.desktopFile.readAsLines(),
      contains(r'Exec="/home/a b/100%% \\$x \\"y\\" \\`z\\` \\\\w/remoto"'),
    );
  });

  test('respeta que el escritorio lo haya desactivado', () async {
    final a = await enabled('/opt/remoto');
    await a.desktopFile.writeAsString('Hidden=true\n', mode: FileMode.append);
    expect(await a.isEnabled(), isFalse);
    await a.setEnabled(true);
    expect(await a.isEnabled(), isTrue);
  });

  test('al abrir una versión nueva desde otra carpeta actualiza Exec si estaba activo',
      () async {
    final temp = await Directory.systemTemp.createTemp('remoto_autostart_');
    addTearDown(() => temp.delete(recursive: true));

    final v1 = LinuxAutostart(
      autostartDir: temp.path,
      executablePath: '/opt/remoto-v1/remoto',
    );
    await v1.setEnabled(true);
    expect(await v1.desktopFile.readAsString(), contains('/opt/remoto-v1/remoto'));

    final v2 = LinuxAutostart(
      autostartDir: temp.path,
      executablePath: '/opt/remoto-v2/remoto',
    );
    expect(await v2.isEnabled(), isTrue);
    await v2.setEnabled(true);
    final updated = await v2.desktopFile.readAsString();
    expect(updated, contains('Exec="/opt/remoto-v2/remoto"'));
    expect(updated, isNot(contains('/opt/remoto-v1/remoto')));
  });

  test('no reactiva el arranque si el escritorio dejó Hidden = true con espacios',
      () async {
    final a = await enabled('/opt/remoto-v1/remoto');
    await a.desktopFile.writeAsString('Hidden = true \n', mode: FileMode.append);

    final v2 = LinuxAutostart(
      autostartDir: a.desktopFile.parent.path,
      executablePath: '/opt/remoto-v2/remoto',
    );
    // Misma condición que usa Autostart.refresh(): solo reescribe si isEnabled().
    expect(await v2.isEnabled(), isFalse);
    if (await v2.isEnabled()) await v2.setEnabled(true);
    expect(await v2.desktopFile.readAsString(), contains('/opt/remoto-v1/remoto'));
  });

  test('interpreta X-GNOME-Autostart-enabled ausente, en true y en false',
      () async {
    final temp = await Directory.systemTemp.createTemp('remoto_autostart_');
    addTearDown(() => temp.delete(recursive: true));

    final v1 = LinuxAutostart(
      autostartDir: temp.path,
      executablePath: '/opt/remoto-v1/remoto',
    );
    final v2 = LinuxAutostart(
      autostartDir: temp.path,
      executablePath: '/opt/remoto-v2/remoto',
    );

    // Clave ausente: un .desktop sin Hidden ni X-GNOME-Autostart-enabled cuenta como activo.
    await v1.desktopFile.writeAsString(
      '[Desktop Entry]\nType=Application\nName=Remoto\nExec="/opt/remoto-v1/remoto"\n',
    );
    expect(await v1.isEnabled(), isTrue);

    // Clave en true: activo.
    await v1.setEnabled(true);
    expect(await v1.isEnabled(), isTrue);

    // Clave en false: desactivado; abrir una versión nueva no debe reactivarlo.
    final disabled = (await v1.desktopFile.readAsString()).replaceFirst(
      'X-GNOME-Autostart-enabled=true',
      'X-GNOME-Autostart-enabled=false',
    );
    await v1.desktopFile.writeAsString(disabled);
    expect(await v2.isEnabled(), isFalse);
    if (await v2.isEnabled()) await v2.setEnabled(true);
    expect(
      await v2.desktopFile.readAsString(),
      contains('/opt/remoto-v1/remoto'),
    );

    // Activarlo explícitamente desde la app vuelve a habilitarlo y apunta a v2.
    await v2.setEnabled(true);
    expect(await v2.isEnabled(), isTrue);
    expect(
      await v2.desktopFile.readAsString(),
      contains('/opt/remoto-v2/remoto'),
    );
  });
}
