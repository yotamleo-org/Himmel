import { DatabaseSync } from 'node:sqlite';

const db = new DatabaseSync(process.argv[2]);
db.exec('DROP TRIGGER events_no_update');
db.exec("UPDATE events SET subject = 'x' WHERE id = 2");
db.close();
