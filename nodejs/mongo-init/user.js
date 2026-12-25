// The app gets a user for its own database instead of root.
db.getSiblingDB(process.env.MONGO_INITDB_DATABASE).createUser({
  user: process.env.APP_USERNAME,
  pwd: process.env.APP_PASSWORD,
  roles: [{ role: "readWrite", db: process.env.MONGO_INITDB_DATABASE }],
});
