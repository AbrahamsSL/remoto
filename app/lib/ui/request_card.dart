import 'package:material_ui/material_ui.dart';

import '../host/host_service.dart';

/// Pregunta si aceptar una conexión o un emparejamiento.
class RequestCard extends StatelessWidget {
  const RequestCard({super.key, required this.request});
  final PendingRequest request;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final code = request.pairingCode;
    return Card(
      margin: EdgeInsets.zero,
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              code == null
                  ? '"${request.name}" quiere controlar este equipo'
                  : '"${request.name}" quiere emparejarse con este equipo',
              style: text.titleMedium,
            ),
            const SizedBox(height: 4),
            if (code == null)
              const Text('Su identidad está comprobada. Verá tu pantalla.')
            else ...[
              Text(code, style: text.displaySmall),
              const Text(
                'Acepta solo si el celular muestra este mismo número. Podrá '
                'controlar este equipo hasta que lo revoques.',
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: () => request.answer(true),
                  child: Text(code == null ? 'Permitir' : 'Emparejar'),
                ),
                OutlinedButton(
                  onPressed: () => request.answer(false),
                  child: const Text('Rechazar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
