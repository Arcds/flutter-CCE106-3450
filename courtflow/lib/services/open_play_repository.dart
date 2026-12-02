import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/open_play_model.dart';
import 'firestore_paths.dart';
import 'functions_service.dart';

class OpenPlayRepository {
  OpenPlayRepository({
    FirebaseFirestore? firestore,
    FunctionsService? functions,
  }) : _db = firestore ?? FirebaseFirestore.instance,
       _functions = functions ?? FunctionsService();

  final FirebaseFirestore _db;
  final FunctionsService _functions;

  Stream<List<OpenPlaySession>> watchFacilitySessions(String facilityId) {
    return FirestorePaths.openPlaySessions(
      _db,
      facilityId,
    ).orderBy('date').snapshots().map(_mapDocs);
  }

  Future<void> joinSession({
    required String facilityId,
    required String sessionId,
  }) {
    return _functions.joinOpenPlay(
      facilityId: facilityId,
      sessionId: sessionId,
    );
  }

  Future<void> leaveSession({
    required String facilityId,
    required String sessionId,
  }) {
    return _functions.leaveOpenPlay(
      facilityId: facilityId,
      sessionId: sessionId,
    );
  }

  List<OpenPlaySession> _mapDocs(QuerySnapshot<Map<String, dynamic>> snapshot) {
    final sessions = [
      for (final doc in snapshot.docs)
        OpenPlaySession.fromMap(doc.id, doc.data()),
    ];
    sessions.sort((a, b) => a.date.compareTo(b.date));
    return sessions;
  }
}
