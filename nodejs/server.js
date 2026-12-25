// A small service to start from: notes are kept in MongoDB, and Redis counts
// how many an address may write per minute.
import { createServer } from "node:http";
import { MongoClient } from "mongodb";
import { createClient } from "redis";

const env = process.env;
const PER_MINUTE = 30;

const mongo = new MongoClient(`mongodb://${env.DB_HOST}`, {
  auth: { username: env.DB_USERNAME, password: env.DB_PASSWORD },
  authSource: env.DB_DATABASE,
  serverSelectionTimeoutMS: 2000,
});
const notes = mongo.db(env.DB_DATABASE).collection("notes");

const redis = createClient({
  url: `redis://${env.REDIS_HOST}`,
  password: env.REDIS_PASSWORD,
  disableOfflineQueue: true, // fail at once instead of waiting for Redis
});
redis.on("error", (e) => console.error("redis:", e.message || e.code));

async function health() {
  const [db, cache] = await Promise.allSettled([mongo.db(env.DB_DATABASE).command({ ping: 1 }), redis.ping()]);
  const word = (r) => (r.status === "fulfilled" ? "ok" : "down");
  // Without Redis there is no limit, but the service works.
  return [db.status === "fulfilled" ? 200 : 503, { mongo: word(db), redis: word(cache) }];
}

// Behind a proxy every request has the address of the proxy: take the visitor
// from the header it sets, and only if nobody can go around the proxy.
async function tooMany(address) {
  try {
    const key = `writes:${address}:${Math.floor(Date.now() / 60_000)}`;
    const [count] = await redis.multi().incr(key).expire(key, 60).exec();
    return count > PER_MINUTE;
  } catch {
    return false;
  }
}

async function readJSON(req) {
  req.setEncoding("utf8"); // a character may be split between two chunks
  let body = "";
  for await (const chunk of req) {
    body += chunk;
    if (body.length > 4096) return null;
  }
  try {
    return JSON.parse(body);
  } catch {
    return null;
  }
}

async function route(req) {
  switch (`${req.method} ${req.url}`) {
    case "GET /healthz":
      return health();
    case "GET /notes":
      return [200, (await notes.find().sort({ _id: -1 }).limit(100).toArray()).map((n) => n.text)];
    case "POST /notes": {
      if (await tooMany(req.socket.remoteAddress)) return [429, { error: "too many notes, wait a minute" }];
      const text = (await readJSON(req))?.text;
      if (typeof text !== "string" || text.length < 1 || text.length > 500) {
        return [400, { error: "text must have 1 to 500 characters" }];
      }
      await notes.insertOne({ text });
      return [201, { text }];
    }
  }
  return [404, { error: "not found" }];
}

const server = createServer(async (req, res) => {
  let answer;
  try {
    answer = await route(req);
  } catch (e) {
    console.error(e.message);
    answer = [500, { error: "internal error" }];
  }
  res.writeHead(answer[0], { "Content-Type": "application/json" }).end(JSON.stringify(answer[1]) + "\n");
});

redis.connect().catch(() => {}); // it keeps trying, errors are logged above
server.listen(env.PORT ?? 3000, () => console.log("listening on", server.address().port));

// "docker compose stop" waits 10 seconds before it kills.
for (const signal of ["SIGTERM", "SIGINT"]) {
  process.once(signal, () => {
    server.close(async () => {
      redis.destroy();
      await mongo.close();
    });
  });
}
