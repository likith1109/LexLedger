"""Private GridFS bucket. Mongo metadata never grants user access."""
from datetime import datetime, timezone
import hashlib
import gridfs
from .config import required
from .db import mongo_client

MAX_BYTES = 20 * 1024 * 1024
BUCKET = 'vault'


class Storage:
    def __enter__(self):
        self.client = mongo_client()
        self.db = self.client[required('MONGO_DB')]
        self.fs = gridfs.GridFS(self.db, collection=BUCKET)
        return self

    def __exit__(self, *args):
        self.client.close()

    def read(self, id):
        with self.fs.get(str(id)) as source:
            data = source.read(MAX_BYTES + 1)
            if len(data) > MAX_BYTES:
                raise ValueError('Stored file exceeds its permitted bound')
            return data

    def stage(self, id, data, filename):
        # Caller holds upload's SQL advisory lock and has confirmed it is not registered.
        try:
            if self.fs.exists(str(id)) and self.read(id) == data:
                return
        except (gridfs.errors.GridFSError, ValueError):
            pass
        self.delete(id)  # Also removes interrupted chunks without a files record.
        self.fs.put(data, _id=str(id), filename=filename,
                    metadata={'staged': True, 'created_at': datetime.now(timezone.utc)})

    def finalize(self, id):
        self.db[BUCKET + '.files'].update_one({'_id': str(id)}, {'$set': {'metadata.staged': False}})

    def delete(self, id):
        self.fs.delete(str(id))


def sha256(data):
    return hashlib.sha256(data).hexdigest()
