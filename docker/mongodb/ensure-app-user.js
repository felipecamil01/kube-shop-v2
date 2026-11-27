const fs = require('fs');
const rootPassword = fs.readFileSync(process.env.MONGO_INITDB_ROOT_PASSWORD_FILE, 'utf8').trim();
const appPassword = fs.readFileSync(process.env.MONGO_APP_PASSWORD_FILE, 'utf8').trim();
const username = process.env.MONGO_APP_USERNAME;
const adminDb = db.getSiblingDB('admin');

if (!adminDb.auth('admin', rootPassword).ok) {
  print('MongoDB root authentication failed while reconciling the application user.');
  quit(2);
}

const appDb = db.getSiblingDB('kubeshop');
const roles = [{ role: 'readWrite', db: 'kubeshop' }];
const result = appDb.getUser(username)
  ? appDb.runCommand({ updateUser: username, pwd: appPassword, roles })
  : appDb.runCommand({ createUser: username, pwd: appPassword, roles });

if (result.ok !== 1 || !appDb.auth(username, appPassword).ok) {
  print('Could not create or verify the MongoDB application user.');
  quit(1);
}

if (appDb.runCommand({ ping: 1 }).ok !== 1) quit(1);
