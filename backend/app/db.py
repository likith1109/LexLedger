"""SQLAlchemy Core is used against the migration-owned schema; no create_all."""
from functools import lru_cache
from sqlalchemy import MetaData, create_engine
from pymongo import MongoClient
from .config import required


@lru_cache
def engine():
    return create_engine(required("DATABASE_URL"), pool_pre_ping=True,
                         connect_args={"connect_timeout": 3})


@lru_cache
def runtime_engine():
    """The serving path never falls back to the migration owner."""
    db = create_engine(required("RUNTIME_DATABASE_URL"), pool_pre_ping=True,
                       pool_size=5, max_overflow=5, connect_args={"connect_timeout": 3})
    with db.connect() as c:
        role = c.exec_driver_sql("SELECT current_user,rolsuper,rolbypassrls,rolcreaterole,rolcreatedb FROM pg_roles WHERE rolname=current_user").one()
        if role[0] != "lexledger_runtime" or any(role[1:]):
            db.dispose()
            raise RuntimeError("API requires the restricted lexledger_runtime role")
        if c.exec_driver_sql("SELECT count(*) FROM pg_auth_members WHERE member=(SELECT oid FROM pg_roles WHERE rolname=current_user)").scalar():
            raise RuntimeError("Runtime role must have no role memberships")
    return db


@lru_cache
def metadata():
    schema = MetaData()
    schema.reflect(bind=engine())
    return schema


def mongo_client():
    return MongoClient(required("MONGO_URI"), serverSelectionTimeoutMS=3000,
                       connectTimeoutMS=3000)


@lru_cache
def worker_engine():
    db=create_engine(required('WORKER_DATABASE_URL'),pool_pre_ping=True,connect_args={'connect_timeout':3})
    with db.connect() as c:
        role=c.exec_driver_sql('SELECT current_user,rolsuper,rolbypassrls,rolcreaterole,rolcreatedb FROM pg_roles WHERE rolname=current_user').one()
        if role[0]!='lexledger_worker' or any(role[1:]) or c.exec_driver_sql('SELECT count(*) FROM pg_auth_members WHERE member=(SELECT oid FROM pg_roles WHERE rolname=current_user)').scalar():
            raise RuntimeError('Worker requires restricted lexledger_worker without role memberships')
    return db
