import 'dart:convert';
import '../data/local_db.dart';
import 'api_service.dart';

class SyncEngine {
  static final SyncEngine instance = SyncEngine._internal();
  SyncEngine._internal();

  bool _isFlushing = false;

  Future<int> flushOutbox() async {
    if (_isFlushing || ApiService.instance.token == null) return 0;
    _isFlushing = true;
    int synced = 0;

    try {
      final pending = await LocalDb.instance.getPendingOutboxEvents();
      for (final row in pending) {
        final eventId = row['eventId'] as String;
        final eventType = row['eventType'] as String;
        final payload = jsonDecode(row['payloadJson'] as String) as Map<String, dynamic>;

        try {
          late Map<String, dynamic> res;
          switch (eventType) {
            case 'ADD_TXN':
              res = await ApiService.instance.post('/api/transactions', payload);
              break;
            case 'UPDATE_TXN':
              final id = payload['id'];
              res = await ApiService.instance.patch('/api/transactions/$id', payload);
              break;
            case 'DELETE_TXN':
              final id = payload['id'];
              res = await ApiService.instance.delete('/api/transactions/$id');
              break;
            case 'CONVERT_INBOX':
              res = await ApiService.instance.post('/api/inbox/convert', payload);
              break;
            case 'DISMISS_INBOX':
              res = await ApiService.instance.post('/api/inbox/dismiss', payload);
              break;
            case 'PAYMENT_ATTEMPT':
              res = await ApiService.instance.post('/api/payment-attempts', payload);
              break;
            default:
              res = {'success': true};
              break;
          }
          // Never drop an off-line mutation: only remove from outbox on real success.
          if (res['error'] != null) {
            throw StateError(res['error'].toString());
          }
          await LocalDb.instance.markOutboxDone(eventId);
          synced++;
        } catch (_) {
          await LocalDb.instance.incrementOutboxRetry(eventId);
          break; // Stop FIFO flush on network/server failure
        }
      }
    } finally {
      _isFlushing = false;
    }

    return synced;
  }
}
