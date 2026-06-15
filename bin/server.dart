import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

const _defaultMongoUri =
    'mongodb+srv://visaramadhan28_db_user:cXM8TZ3xVeRGYDYm@cluster0.vnkh9ov.mongodb.net/?appName=Cluster0';

class SmartPlayServer {
  SmartPlayServer(this.db)
      : users = db.collection('users'),
        activities = db.collection('activities');

  final Db db;
  final DbCollection users;
  final DbCollection activities;

  Router get router {
    final router = Router();

    router.get('/health', (Request request) {
      return _jsonResponse({'status': 'ok'});
    });

    router.post('/auth/register', (Request request) async {
      final body = await _readJson(request);
      final name = (body['name'] ?? '').toString().trim();
      final email = (body['email'] ?? '').toString().trim().toLowerCase();
      final password = (body['password'] ?? '').toString();
      final age = int.tryParse('${body['age'] ?? ''}') ?? 0;

      if (name.isEmpty || email.isEmpty || password.length < 4 || age < 1) {
        return _jsonResponse(
          {'message': 'Data pendaftaran tidak lengkap atau tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      final existing = await users.findOne(where.eq('email', email));
      if (existing != null) {
        return _jsonResponse(
          {'message': 'Email sudah terdaftar.'},
          statusCode: HttpStatus.conflict,
        );
      }

      final userId = ObjectId();
      final user = <String, dynamic>{
        '_id': userId,
        'name': name,
        'email': email,
        'age': age,
        'passwordHash': _hashPassword(password),
        'scores': _emptyScores(),
        'createdAt': DateTime.now().toUtc(),
      };

      await users.insertOne(user);
      return _jsonResponse({'user': _serializeUser(user)});
    });

    router.post('/auth/login', (Request request) async {
      final body = await _readJson(request);
      final email = (body['email'] ?? '').toString().trim().toLowerCase();
      final password = (body['password'] ?? '').toString();

      final user = await users.findOne(where.eq('email', email));
      if (user == null || user['passwordHash'] != _hashPassword(password)) {
        return _jsonResponse(
          {'message': 'Email atau password salah.'},
          statusCode: HttpStatus.unauthorized,
        );
      }

      return _jsonResponse({'user': _serializeUser(user)});
    });

    router.patch('/users/<id>', (Request request, String id) async {
      final body = await _readJson(request);
      final name = (body['name'] ?? '').toString().trim();
      final age = int.tryParse('${body['age'] ?? ''}') ?? 0;

      if (name.isEmpty || age < 1) {
        return _jsonResponse(
          {'message': 'Nama atau umur tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      final objectId = _parseId(id);
      if (objectId == null) {
        return _jsonResponse(
          {'message': 'ID pengguna tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      await users.updateOne(
        where.id(objectId),
        modify.set('name', name).set('age', age),
      );

      final updatedUser = await users.findOne(where.id(objectId));
      if (updatedUser == null) {
        return _jsonResponse(
          {'message': 'Pengguna tidak ditemukan.'},
          statusCode: HttpStatus.notFound,
        );
      }

      return _jsonResponse({'user': _serializeUser(updatedUser)});
    });

    router.get('/users/<id>/scores', (Request request, String id) async {
      final user = await _findUserById(id);
      if (user == null) {
        return _jsonResponse(
          {'message': 'Pengguna tidak ditemukan.'},
          statusCode: HttpStatus.notFound,
        );
      }

      return _jsonResponse({'scores': _serializeScores(user['scores'])});
    });

    router.post('/users/<id>/scores/reset', (Request request, String id) async {
      final objectId = _parseId(id);
      if (objectId == null) {
        return _jsonResponse(
          {'message': 'ID pengguna tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      await users.updateOne(
        where.id(objectId),
        modify.set('scores', _emptyScores()),
      );

      await activities.insertOne({
        '_id': ObjectId(),
        'userId': objectId,
        'activityType': 'system',
        'title': 'Reset Skor',
        'description': 'Pengguna mengatur ulang skor.',
        'score': 0,
        'maxScore': 0,
        'createdAt': DateTime.now().toUtc(),
      });

      return _jsonResponse({'scores': _emptyScores()});
    });

    router.get('/users/<id>/activities', (Request request, String id) async {
      final objectId = _parseId(id);
      if (objectId == null) {
        return _jsonResponse(
          {'message': 'ID pengguna tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      final items = await activities
          .find(where
              .eq('userId', objectId)
              .sortBy('createdAt', descending: true))
          .toList();

      return _jsonResponse({
        'activities': items.map(_serializeActivity).toList(),
      });
    });

    router.post('/users/<id>/activities', (Request request, String id) async {
      final body = await _readJson(request);
      final objectId = _parseId(id);
      if (objectId == null) {
        return _jsonResponse(
          {'message': 'ID pengguna tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      final title = (body['title'] ?? '').toString().trim();
      final description = (body['description'] ?? '').toString().trim();
      final activityType = (body['activityType'] ?? '').toString().trim();
      final score = int.tryParse('${body['score'] ?? ''}') ?? 0;
      final maxScore = int.tryParse('${body['maxScore'] ?? ''}') ?? 0;

      if (title.isEmpty || activityType.isEmpty) {
        return _jsonResponse(
          {'message': 'Aktivitas tidak valid.'},
          statusCode: HttpStatus.badRequest,
        );
      }

      await activities.insertOne({
        '_id': ObjectId(),
        'userId': objectId,
        'activityType': activityType,
        'title': title,
        'description': description,
        'score': score,
        'maxScore': maxScore,
        'createdAt': DateTime.now().toUtc(),
      });

      if (_isScoreActivity(activityType)) {
        final user = await users.findOne(where.id(objectId));
        if (user != null) {
          final scores = Map<String, dynamic>.from(
            user['scores'] as Map? ?? _emptyScores(),
          );
          scores[activityType] = score;
          scores['total'] = (scores['balloon'] as int? ?? 0) +
              (scores['feed'] as int? ?? 0) +
              (scores['treasure'] as int? ?? 0);
          await users.updateOne(
            where.id(objectId),
            modify.set('scores', scores),
          );
        }
      }

      final refreshedUser = await users.findOne(where.id(objectId));
      return _jsonResponse({
        'ok': true,
        'scores': _serializeScores(refreshedUser?['scores']),
      });
    });

    return router;
  }

  Future<Map<String, dynamic>?> _findUserById(String id) async {
    final objectId = _parseId(id);
    if (objectId == null) return null;
    return users.findOne(where.id(objectId));
  }
}

Future<void> main() async {
  final mongoUri = Platform.environment['MONGODB_URI'] ?? _defaultMongoUri;
  final db = Db(mongoUri);
  await db.open();

  final server = SmartPlayServer(db);
  final handler = const Pipeline()
      .addMiddleware(_corsMiddleware())
      .addMiddleware(logRequests())
      .addHandler(server.router.call);

  final port = int.tryParse(Platform.environment['PORT'] ?? '8080') ?? 8080;
  final httpServer =
      await shelf_io.serve(handler, InternetAddress.anyIPv4, port);
  stdout.writeln(
    'SmartPlay server berjalan di http://${httpServer.address.host}:$port',
  );
}

Middleware _corsMiddleware() {
  return (Handler innerHandler) {
    return (Request request) async {
      if (request.method == 'OPTIONS') {
        return Response.ok('', headers: _corsHeaders);
      }
      final response = await innerHandler(request);
      return response.change(headers: {
        ...response.headers,
        ..._corsHeaders,
      });
    };
  };
}

Map<String, String> get _corsHeaders => const {
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Methods': 'GET, POST, PATCH, OPTIONS',
      'Access-Control-Allow-Headers': 'Origin, Content-Type',
      'Content-Type': 'application/json',
    };

Future<Map<String, dynamic>> _readJson(Request request) async {
  final body = await request.readAsString();
  if (body.trim().isEmpty) return <String, dynamic>{};
  final decoded = jsonDecode(body);
  if (decoded is Map<String, dynamic>) return decoded;
  return <String, dynamic>{};
}

Response _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return Response(
    statusCode,
    body: jsonEncode(body),
    headers: _corsHeaders,
  );
}

String _hashPassword(String password) {
  return sha256.convert(utf8.encode(password)).toString();
}

ObjectId? _parseId(String id) {
  try {
    return ObjectId.fromHexString(id);
  } catch (_) {
    return null;
  }
}

bool _isScoreActivity(String type) {
  return type == 'balloon' || type == 'feed' || type == 'treasure';
}

Map<String, dynamic> _emptyScores() => {
      'balloon': 0,
      'feed': 0,
      'treasure': 0,
      'total': 0,
    };

Map<String, dynamic> _serializeUser(Map<String, dynamic> user) {
  return {
    'id': (user['_id'] as ObjectId).oid,
    'name': user['name'],
    'email': user['email'],
    'age': user['age'],
    'scores': _serializeScores(user['scores']),
  };
}

Map<String, dynamic> _serializeScores(dynamic rawScores) {
  final scores = Map<String, dynamic>.from(rawScores as Map? ?? _emptyScores());
  return {
    'balloon': scores['balloon'] ?? 0,
    'feed': scores['feed'] ?? 0,
    'treasure': scores['treasure'] ?? 0,
    'total': scores['total'] ?? 0,
  };
}

Map<String, dynamic> _serializeActivity(Map<String, dynamic> item) {
  return {
    'id': (item['_id'] as ObjectId).oid,
    'userId': (item['userId'] as ObjectId).oid,
    'activityType': item['activityType'],
    'title': item['title'],
    'description': item['description'] ?? '',
    'score': item['score'] ?? 0,
    'maxScore': item['maxScore'] ?? 0,
    'createdAt': (item['createdAt'] as DateTime?)?.toIso8601String(),
  };
}
