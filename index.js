const crypto = require('crypto');
require('dotenv').config();
const express = require('express');
const cors = require('cors');
const { MongoClient, ObjectId } = require('mongodb');

const defaultAllowedOrigins = [
  'http://localhost:3000',
  'http://127.0.0.1:3000',
  'http://localhost:5050',
  'http://127.0.0.1:5050',
  'http://localhost:8080',
  'http://127.0.0.1:8080',
];

const app = express();

const mongoUri = process.env.MONGODB_URI || '';
const dbName = process.env.MONGODB_DB || 'smartplay';
const port = Number(process.env.PORT || 8080);
const allowedOrigins = (process.env.CORS_ALLOWED_ORIGINS || defaultAllowedOrigins.join(','))
  .split(',')
  .map((origin) => origin.trim())
  .filter(Boolean);
const allowedOriginRegex = process.env.CORS_ALLOWED_ORIGIN_REGEX
  ? new RegExp(process.env.CORS_ALLOWED_ORIGIN_REGEX)
  : null;

function isOriginAllowed(origin) {
  if (!origin) return true;
  if (allowedOrigins.includes(origin)) return true;
  if (allowedOriginRegex && allowedOriginRegex.test(origin)) return true;
  return false;
}

app.use(
  cors({
    origin(origin, callback) {
      if (isOriginAllowed(origin)) {
        return callback(null, true);
      }
      return callback(new Error('Origin not allowed by CORS'));
    },
    methods: ['GET', 'POST', 'PATCH', 'OPTIONS'],
    allowedHeaders: ['Content-Type', 'Authorization'],
    optionsSuccessStatus: 204,
  })
);
app.use(express.json());

let db;
let clientPromise;

async function connectToDatabase() {
  if (db) return db;
  if (!mongoUri.trim()) {
    throw new Error('MONGODB_URI belum diatur di environment.');
  }
  if (!clientPromise) {
    const client = new MongoClient(mongoUri, {
      serverSelectionTimeoutMS: 10000,
      connectTimeoutMS: 10000,
    });
    clientPromise = client.connect().then((connectedClient) => {
      db = connectedClient.db(dbName);
      return db;
    });
  }
  return clientPromise;
}

function hashPassword(password) {
  return crypto.createHash('sha256').update(password).digest('hex');
}

function emptyScores() {
  return {
    balloon: 0,
    feed: 0,
    treasure: 0,
    total: 0,
  };
}

function normalizeScores(scores = {}) {
  const result = {
    balloon: Number(scores.balloon || 0),
    feed: Number(scores.feed || 0),
    treasure: Number(scores.treasure || 0),
    total: Number(scores.total || 0),
  };
  result.total = result.balloon + result.feed + result.treasure;
  return result;
}

function serializeUser(user) {
  return {
    id: String(user._id),
    name: user.name,
    email: user.email,
    age: user.age,
    scores: normalizeScores(user.scores),
  };
}

function serializeActivity(item) {
  return {
    id: String(item._id),
    userId: String(item.userId),
    activityType: item.activityType,
    title: item.title,
    description: item.description || '',
    score: Number(item.score || 0),
    maxScore: Number(item.maxScore || 0),
    createdAt: item.createdAt instanceof Date ? item.createdAt.toISOString() : null,
  };
}

function usersCollection() {
  return db.collection('users');
}

function activitiesCollection() {
  return db.collection('activities');
}

async function findUserById(id) {
  if (!ObjectId.isValid(id)) return null;
  return usersCollection().findOne({ _id: new ObjectId(id) });
}

app.use(async (req, res, next) => {
  if (req.path === '/health') {
    return next();
  }

  try {
    await connectToDatabase();
    return next();
  } catch (error) {
    return res.status(500).json({
      message: 'Gagal terhubung ke MongoDB Atlas.',
      detail: error.message || 'Unknown error',
    });
  }
});

app.get('/health', (req, res) => {
  res.json({ status: 'ok', dbConnected: Boolean(db) });
});

app.use((error, req, res, next) => {
  if (error?.message === 'Origin not allowed by CORS') {
    return res.status(403).json({
      message: 'Origin tidak diizinkan oleh CORS.',
      origin: req.headers.origin || '',
    });
  }
  return next(error);
});

app.post('/auth/register', async (req, res) => {
  try {
    const name = String(req.body.name || '').trim();
    const email = String(req.body.email || '').trim().toLowerCase();
    const password = String(req.body.password || '');
    const age = Number(req.body.age || 0);

    if (!name || !email || password.length < 4 || age < 1) {
      return res.status(400).json({
        message: 'Data pendaftaran tidak lengkap atau tidak valid.',
      });
    }

    const existing = await usersCollection().findOne({ email });
    if (existing) {
      return res.status(409).json({ message: 'Email sudah terdaftar.' });
    }

    const user = {
      name,
      email,
      age,
      passwordHash: hashPassword(password),
      scores: emptyScores(),
      createdAt: new Date(),
    };

    const result = await usersCollection().insertOne(user);
    user._id = result.insertedId;
    return res.json({ user: serializeUser(user) });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal register.' });
  }
});

app.post('/auth/login', async (req, res) => {
  try {
    const email = String(req.body.email || '').trim().toLowerCase();
    const password = String(req.body.password || '');

    const user = await usersCollection().findOne({ email });
    if (!user || user.passwordHash !== hashPassword(password)) {
      return res.status(401).json({ message: 'Email atau password salah.' });
    }

    return res.json({ user: serializeUser(user) });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal login.' });
  }
});

app.patch('/users/:id', async (req, res) => {
  try {
    const { id } = req.params;
    const name = String(req.body.name || '').trim();
    const age = Number(req.body.age || 0);

    if (!ObjectId.isValid(id)) {
      return res.status(400).json({ message: 'ID pengguna tidak valid.' });
    }
    if (!name || age < 1) {
      return res.status(400).json({ message: 'Nama atau umur tidak valid.' });
    }

    await usersCollection().updateOne(
      { _id: new ObjectId(id) },
      { $set: { name, age } }
    );

    const user = await findUserById(id);
    if (!user) {
      return res.status(404).json({ message: 'Pengguna tidak ditemukan.' });
    }

    await activitiesCollection().insertOne({
      userId: new ObjectId(id),
      activityType: 'system',
      title: 'Kemas Kini Profil',
      description: 'Profil pengguna diperbarui.',
      score: 0,
      maxScore: 0,
      createdAt: new Date(),
    });

    return res.json({ user: serializeUser(user) });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal memperbarui profil.' });
  }
});

app.get('/users/:id/scores', async (req, res) => {
  try {
    const user = await findUserById(req.params.id);
    if (!user) {
      return res.status(404).json({ message: 'Pengguna tidak ditemukan.' });
    }
    return res.json({ scores: normalizeScores(user.scores) });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal mengambil skor.' });
  }
});

app.post('/users/:id/scores/reset', async (req, res) => {
  try {
    const { id } = req.params;
    if (!ObjectId.isValid(id)) {
      return res.status(400).json({ message: 'ID pengguna tidak valid.' });
    }

    const scores = emptyScores();
    await usersCollection().updateOne(
      { _id: new ObjectId(id) },
      { $set: { scores } }
    );

    await activitiesCollection().insertOne({
      userId: new ObjectId(id),
      activityType: 'system',
      title: 'Reset Skor',
      description: 'Pengguna mengatur ulang skor.',
      score: 0,
      maxScore: 0,
      createdAt: new Date(),
    });

    return res.json({ scores });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal reset skor.' });
  }
});

app.get('/users/:id/activities', async (req, res) => {
  try {
    const { id } = req.params;
    if (!ObjectId.isValid(id)) {
      return res.status(400).json({ message: 'ID pengguna tidak valid.' });
    }

    const items = await activitiesCollection()
      .find({ userId: new ObjectId(id) })
      .sort({ createdAt: -1 })
      .toArray();

    return res.json({
      activities: items.map(serializeActivity),
    });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal mengambil riwayat.' });
  }
});

app.post('/users/:id/activities', async (req, res) => {
  try {
    const { id } = req.params;
    if (!ObjectId.isValid(id)) {
      return res.status(400).json({ message: 'ID pengguna tidak valid.' });
    }

    const activityType = String(req.body.activityType || '').trim();
    const title = String(req.body.title || '').trim();
    const description = String(req.body.description || '').trim();
    const score = Number(req.body.score || 0);
    const maxScore = Number(req.body.maxScore || 0);

    if (!activityType || !title) {
      return res.status(400).json({ message: 'Aktivitas tidak valid.' });
    }

    await activitiesCollection().insertOne({
      userId: new ObjectId(id),
      activityType,
      title,
      description,
      score,
      maxScore,
      createdAt: new Date(),
    });

    if (['balloon', 'feed', 'treasure'].includes(activityType)) {
      const user = await findUserById(id);
      if (user) {
        const scores = normalizeScores({
          ...emptyScores(),
          ...(user.scores || {}),
          [activityType]: score,
        });

        await usersCollection().updateOne(
          { _id: new ObjectId(id) },
          { $set: { scores } }
        );
      }
    }

    const refreshedUser = await findUserById(id);
    return res.json({
      ok: true,
      scores: normalizeScores(refreshedUser ? refreshedUser.scores : emptyScores()),
    });
  } catch (error) {
    return res.status(500).json({ message: error.message || 'Gagal menyimpan aktivitas.' });
  }
});

async function startServer() {
  await connectToDatabase();
  app.listen(port, () => {
    process.stdout.write(`SmartPlay server berjalan di http://127.0.0.1:${port}\n`);
  });
}

if (require.main === module) {
  startServer().catch((error) => {
    process.stderr.write(
      `Gagal terhubung ke MongoDB Atlas.\n${error.stack || error.message}\n`
    );
    process.exit(1);
  });
}

module.exports = app;
