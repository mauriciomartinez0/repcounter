"""Clientes administrados (sin la app) y reclamar la cuenta."""

import time
import uuid
from concurrent.futures import ThreadPoolExecutor

import psycopg
import pytest

from app.routers import auth as auth_router
from tests.conftest import TEST_URL, auth, make_routine, make_session, register


def me(client, headers) -> dict:
    return client.get("/me", headers=headers).json()


@pytest.fixture
def trainer(client) -> dict:
    h = auth(register(client, email="tomas@correo.com", name="Tomás"))
    assert client.patch("/me", headers=h, json={"isTrainer": True}).status_code == 200
    return h


def create(client, trainer, name="Luis", cid=None):
    cid = cid or str(uuid.uuid4())
    r = client.post("/trainer/clients", headers=trainer, json={"id": cid, "name": name})
    assert r.status_code == 201, r.text
    return cid


def base(cid):
    return f"/trainer/clients/{cid}"


def claim_code(client, trainer, cid) -> dict:
    r = client.post(f"{base(cid)}/claim-code", headers=trainer)
    assert r.status_code == 201, r.text
    return r.json()


def with_history(client, trainer, cid) -> tuple[str, str]:
    """Una rutina y una sesión (de esa rutina) grabadas por el entrenador."""
    rid = str(uuid.uuid4())
    r = client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=make_routine())
    assert r.status_code in (200, 201), r.text
    s = make_session(routine_id=rid)
    r = client.post(f"{base(cid)}/sessions", headers=trainer, json=s)
    assert r.status_code == 201, r.text
    return rid, s["id"]


def sql(query, params=()):
    with psycopg.connect(TEST_URL, autocommit=True) as conn:
        cur = conn.execute(query, params)
        return cur.fetchall() if cur.description else None


def err(r) -> str:
    return r.json()["error"]["code"]


# --- Crear, renombrar, listar ------------------------------------------------


def test_create_is_idempotent_and_listed_as_managed(client, trainer):
    cid = str(uuid.uuid4())
    r = client.post("/trainer/clients", headers=trainer, json={"id": cid, "name": "  Luis  "})
    assert r.status_code == 201
    row = r.json()
    assert row["id"] == cid and row["name"] == "Luis" and row["managed"] is True
    assert row["sessionsThisWeek"] == 0 and row["lastSessionAt"] is None

    again = client.post("/trainer/clients", headers=trainer, json={"id": cid, "name": "Otro"})
    assert again.status_code == 200
    assert again.json() == row

    listed = client.get("/trainer/clients", headers=trainer).json()
    assert [(c["id"], c["managed"]) for c in listed] == [(cid, True)]
    assert client.get(base(cid), headers=trainer).json()["managed"] is True


def test_create_conflict_validation_and_non_trainer(client, trainer):
    cid = create(client, trainer)
    other = auth(register(client, email="otra@correo.com", name="Otra"))
    client.patch("/me", headers=other, json={"isTrainer": True})
    r = client.post("/trainer/clients", headers=other, json={"id": cid, "name": "Luis"})
    assert r.status_code == 409 and err(r) == "id_conflict"
    # El id de una cuenta normal tampoco.
    r = client.post("/trainer/clients", headers=other, json={"id": me(client, trainer)["id"], "name": "X"})
    assert r.status_code == 409 and err(r) == "id_conflict"

    for name in ["", "   ", "x" * 81]:
        r = client.post("/trainer/clients", headers=trainer, json={"id": str(uuid.uuid4()), "name": name})
        assert r.status_code == 422, name

    plain = auth(register(client, email="ana@correo.com", name="Ana"))
    r = client.post("/trainer/clients", headers=plain, json={"id": str(uuid.uuid4()), "name": "L"})
    assert r.status_code == 403 and err(r) == "not_trainer"


def test_rename_managed_only(client, trainer):
    cid = create(client, trainer)
    r = client.patch(base(cid), headers=trainer, json={"name": " Luis M "})
    assert r.status_code == 200 and r.json()["name"] == "Luis M"

    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    code = client.post("/trainer/invitations", headers=trainer).json()["code"]
    client.post(f"/invitations/{code}/accept", headers=ana)
    ana_id = me(client, ana)["id"]
    r = client.patch(base(ana_id), headers=trainer, json={"name": "Anita"})
    assert r.status_code == 403 and err(r) == "client_not_managed"
    r = client.post(f"{base(ana_id)}/claim-code", headers=trainer)
    assert r.status_code == 403 and err(r) == "client_not_managed"
    assert me(client, ana)["name"] == "Ana"


# --- Datos del cliente administrado -------------------------------------------


def test_trainer_crud_on_managed_client(client, trainer):
    cid = create(client, trainer)
    rid, sid = with_history(client, trainer, cid)
    routines = client.get(f"{base(cid)}/routines", headers=trainer).json()["routines"]
    assert [r["id"] for r in routines] == [rid]
    trainer_id = me(client, trainer)["id"]
    assert routines[0]["assignedBy"] == trainer_id

    sessions = client.get(f"{base(cid)}/sessions", headers=trainer).json()["sessions"]
    assert [s["id"] for s in sessions] == [sid] and sessions[0]["recordedBy"] == trainer_id

    progress = client.get(f"{base(cid)}/exercises/bench-press/progress", headers=trainer)
    assert progress.status_code == 200 and progress.json()["points"]
    summary = client.get(f"{base(cid)}/exercise-summary", headers=trainer).json()
    assert [s["exerciseId"] for s in summary] == ["bench-press"]
    assert client.get(base(cid), headers=trainer).json()["sessionsThisWeek"] == 1

    assert client.delete(f"{base(cid)}/sessions/{sid}", headers=trainer).status_code == 204
    assert client.delete(f"{base(cid)}/routines/{rid}", headers=trainer).status_code == 204
    assert client.get(f"{base(cid)}/routines", headers=trainer).json()["routines"] == []


def test_delete_managed_deletes_data_but_invited_keeps_it(client, trainer):
    cid = create(client, trainer)
    with_history(client, trainer, cid)
    claim_code(client, trainer, cid)
    assert client.delete(base(cid), headers=trainer).status_code == 204
    assert sql("SELECT 1 FROM users WHERE id = %s", (cid,)) == []
    assert sql("SELECT 1 FROM workout_sessions WHERE user_id = %s", (cid,)) == []
    assert sql("SELECT 1 FROM client_claims") == []
    assert client.get(base(cid), headers=trainer).status_code == 404
    assert client.delete(base(cid), headers=trainer).status_code == 204

    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    code = client.post("/trainer/invitations", headers=trainer).json()["code"]
    client.post(f"/invitations/{code}/accept", headers=ana)
    ana_id = me(client, ana)["id"]
    with_history(client, trainer, ana_id)
    assert client.delete(base(ana_id), headers=trainer).status_code == 204
    assert client.get(base(ana_id), headers=trainer).status_code == 404
    assert len(client.get("/sessions", headers=ana).json()["sessions"]) == 1


def test_toggling_trainer_mode_keeps_managed_clients(client, trainer):
    cid = create(client, trainer)
    with_history(client, trainer, cid)
    code = claim_code(client, trainer, cid)["code"]
    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    inv = client.post("/trainer/invitations", headers=trainer).json()["code"]
    client.post(f"/invitations/{inv}/accept", headers=ana)
    ana_id = me(client, ana)["id"]

    assert client.patch("/me", headers=trainer, json={"isTrainer": False}).status_code == 200
    assert client.get(base(cid), headers=trainer).status_code == 404
    # El código queda dormido mientras tanto.
    assert client.get(f"/claims/{code}").status_code == 404

    assert client.patch("/me", headers=trainer, json={"isTrainer": True}).status_code == 200
    listed = client.get("/trainer/clients", headers=trainer).json()
    assert [(c["id"], c["managed"]) for c in listed] == [(cid, True)]
    assert len(client.get(f"{base(cid)}/sessions", headers=trainer).json()["sessions"]) == 1
    assert client.get(base(ana_id), headers=trainer).status_code == 404
    assert client.get(f"/claims/{code}").status_code == 200


def test_deleting_trainer_deletes_managed_clients(client, trainer):
    cid = create(client, trainer)
    with_history(client, trainer, cid)
    claim_code(client, trainer, cid)
    assert client.request("DELETE", "/me", headers=trainer, json={"password": "12345678"}).status_code == 204
    assert sql("SELECT 1 FROM users WHERE id = %s", (cid,)) == []
    assert sql("SELECT 1 FROM workout_sessions") == []
    assert sql("SELECT 1 FROM client_claims") == []


# --- Códigos ----------------------------------------------------------------


def test_claim_code_preview_and_errors(client, trainer):
    cid = create(client, trainer)
    with_history(client, trainer, cid)
    first = claim_code(client, trainer, cid)
    code = first["code"]
    assert len(code) == 8 and code.isalnum() and code.isupper()
    assert first["url"] == f"repcounter://claim/{code}" and first["expiresAt"]

    # Sin sesión iniciada, escrito a mano.
    r = client.get(f"/claims/{code[:4].lower()}-{code[4:].lower()}")
    assert r.status_code == 200
    assert r.json() == {"trainer": {"name": "Tomás"}, "client": {"name": "Luis"}, "sessions": 1}

    # Uno nuevo anula el anterior.
    second = claim_code(client, trainer, cid)["code"]
    r = client.get(f"/claims/{code}")
    assert r.status_code == 404 and err(r) == "claim_not_found"
    assert client.get(f"/claims/{second}").status_code == 200

    # Un código de invitación no sirve como código de reclamo.
    inv = client.post("/trainer/invitations", headers=trainer).json()["code"]
    assert err(client.get(f"/claims/{inv}")) == "claim_not_found"
    assert err(client.get("/claims/ZZZZZZZZ")) == "claim_not_found"

    sql("UPDATE client_claims SET expires_at = now() - interval '1 second'")
    r = client.get(f"/claims/{second}")
    assert r.status_code == 410 and err(r) == "claim_expired"
    r = client.post("/auth/register", json={
        "name": "Luis", "email": "luis@correo.com", "password": "12345678", "claimCode": second,
    })
    assert r.status_code == 410 and err(r) == "claim_expired"

    third = claim_code(client, trainer, cid)["code"]
    register_claim(client, third)
    r = client.get(f"/claims/{third}")
    assert r.status_code == 410 and err(r) == "claim_used"
    r = client.post("/auth/register", json={
        "name": "X", "email": "x@correo.com", "password": "12345678", "claimCode": third,
    })
    assert r.status_code == 410 and err(r) == "claim_used"


def test_claim_preview_is_rate_limited(client, monkeypatch):
    from app import ratelimit
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "rate_limit_enabled", True)
    ratelimit.reset()
    codes = [client.get(f"/claims/AAAA{n:04d}").status_code for n in range(21)]
    assert codes[:20] == [404] * 20 and codes[20] == 429
    ratelimit.reset()


# --- Reclamar con una cuenta nueva ---------------------------------------------


def register_claim(client, code, email="luis@correo.com", name="Luis Pérez"):
    r = client.post("/auth/register", json={
        "name": name, "email": email, "password": "12345678", "claimCode": code,
    })
    assert r.status_code == 201, r.text
    return r.json()


def test_register_with_claim_code_becomes_the_managed_user(client, trainer):
    cid = create(client, trainer)
    rid, sid = with_history(client, trainer, cid)
    code = claim_code(client, trainer, cid)["code"]

    tokens = register_claim(client, code)
    assert tokens["user"]["id"] == cid
    assert tokens["user"]["email"] == "luis@correo.com"
    assert tokens["user"]["name"] == "Luis Pérez"
    h = auth(tokens)
    assert [r["id"] for r in client.get("/routines", headers=h).json()["routines"]] == [rid]
    assert [s["id"] for s in client.get("/sessions", headers=h).json()["sessions"]] == [sid]
    assert [t["name"] for t in client.get("/me/trainers", headers=h).json()] == ["Tomás"]

    listed = client.get("/trainer/clients", headers=trainer).json()
    assert [(c["id"], c["managed"], c["name"]) for c in listed] == [(cid, False, "Luis Pérez")]
    r = client.patch(base(cid), headers=trainer, json={"name": "X"})
    assert err(r) == "client_not_managed"

    r = client.post("/auth/login", json={"email": "luis@correo.com", "password": "12345678"})
    assert r.status_code == 200 and r.json()["user"]["id"] == cid
    r = client.post("/auth/refresh", json={"refreshToken": tokens["refreshToken"]})
    assert r.status_code == 200

    # Ya no es administrado: apagar el modo entrenador termina su vínculo.
    client.patch("/me", headers=trainer, json={"isTrainer": False})
    client.patch("/me", headers=trainer, json={"isTrainer": True})
    assert client.get("/trainer/clients", headers=trainer).json() == []


def test_register_with_taken_email_keeps_claim_unused(client, trainer):
    cid = create(client, trainer)
    code = claim_code(client, trainer, cid)["code"]
    r = client.post("/auth/register", json={
        "name": "Luis", "email": "tomas@correo.com", "password": "12345678", "claimCode": code,
    })
    assert r.status_code == 409 and err(r) == "email_taken"
    assert client.get(f"/claims/{code}").status_code == 200
    assert client.get(base(cid), headers=trainer).json()["managed"] is True
    assert register_claim(client, code)["user"]["id"] == cid


def test_google_with_claim_code(client, trainer, monkeypatch):
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "google_client_ids", "app-id")
    claims = {"sub": "g-123", "email": "luis@gmail.com", "email_verified": True, "name": "Luis G"}
    monkeypatch.setattr(auth_router, "_verify_google_token", lambda token, aud: claims)

    cid = create(client, trainer)
    _, sid = with_history(client, trainer, cid)
    code = claim_code(client, trainer, cid)["code"]
    r = client.post("/auth/google", json={"idToken": "x" * 40, "claimCode": code})
    assert r.status_code == 200, r.text
    user = r.json()["user"]
    assert user["id"] == cid and user["hasGoogle"] and not user["hasPassword"]
    assert user["name"] == "Luis G"
    sessions = client.get("/sessions", headers=auth(r.json())).json()["sessions"]
    assert [s["id"] for s in sessions] == [sid]
    # Después entra normal.
    r = client.post("/auth/google", json={"idToken": "x" * 40})
    assert r.json()["user"]["id"] == cid

    # Con una cuenta de Google que ya existe: email_taken y el código sigue libre.
    cid2 = create(client, trainer, name="Otro")
    code2 = claim_code(client, trainer, cid2)["code"]
    r = client.post("/auth/google", json={"idToken": "x" * 40, "claimCode": code2})
    assert r.status_code == 409 and err(r) == "email_taken"
    assert client.get(f"/claims/{code2}").status_code == 200


# --- Reclamar desde una cuenta existente ---------------------------------------


def test_accept_into_existing_account(client, trainer):
    cid = create(client, trainer)
    rid, sid = with_history(client, trainer, cid)
    free = make_session()
    client.post(f"{base(cid)}/sessions", headers=trainer, json=free)
    code = claim_code(client, trainer, cid)["code"]

    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    own_routine = str(uuid.uuid4())
    client.put(f"/routines/{own_routine}", headers=ana, json=make_routine(name="Mía"))
    ana_id = me(client, ana)["id"]

    # Preview sin sesión y aceptación.
    r = client.post(f"/claims/{code}/accept", headers=ana)
    assert r.status_code == 200, r.text
    trainer_id = me(client, trainer)["id"]
    assert r.json() == {
        "trainer": {"id": trainer_id, "name": "Tomás"}, "movedRoutines": 1, "movedSessions": 2,
    }
    # Reintento: igual.
    again = client.post(f"/claims/{code}/accept", headers=ana)
    assert again.status_code == 200 and again.json() == r.json()

    assert sorted(x["id"] for x in client.get("/routines", headers=ana).json()["routines"]) == sorted([rid, own_routine])
    mine = client.get("/sessions", headers=ana).json()["sessions"]
    assert sorted(s["id"] for s in mine) == sorted([sid, free["id"]])
    assert all(len(s["sets"]) == 2 for s in mine)
    assert sql("SELECT 1 FROM users WHERE id = %s", (cid,)) == []
    assert [t["id"] for t in client.get("/me/trainers", headers=ana).json()] == [trainer_id]

    # El entrenador ve al cliente con su id nuevo.
    listed = client.get("/trainer/clients", headers=trainer).json()
    assert [(c["id"], c["managed"]) for c in listed] == [(ana_id, False)]
    for method, path in [("get", base(cid)), ("get", f"{base(cid)}/sessions"),
                         ("post", f"{base(cid)}/sessions")]:
        r = client.request(method, path, headers=trainer,
                           json=make_session() if method == "post" else None)
        assert r.status_code == 410, path
        assert r.json()["error"] | {"message": None} == {
            "code": "client_moved", "message": None, "clientId": ana_id, "name": "Ana",
        }

    # El teléfono del entrenador reintenta subir la sesión al id nuevo.
    session = next(s for s in mine if s["id"] == sid)
    retry = make_session(routine_id=rid) | {"id": sid}
    r = client.post(f"{base(ana_id)}/sessions", headers=trainer, json=retry)
    assert r.status_code == 200 and r.json()["status"] == "duplicate"
    r = client.post(f"{base(ana_id)}/sessions/batch", headers=trainer, json={"sessions": [retry]})
    assert r.json()["results"][0]["status"] == "duplicate"
    # Y sigue pudiendo corregir lo que grabó.
    assert session["recordedBy"] == trainer_id
    r = client.put(f"{base(ana_id)}/routines/{rid}", headers=trainer, json=make_routine(name="Nueva"))
    assert r.status_code == 200 and r.json()["applied"] is True

    # No se puede crear otro cliente con el id viejo.
    r = client.post("/trainer/clients", headers=trainer, json={"id": cid, "name": "X"})
    assert r.status_code == 409

    # Si el cliente se va, el id viejo ya no revela nada.
    client.delete(f"/me/trainers/{trainer_id}", headers=ana)
    assert client.get(base(cid), headers=trainer).status_code == 404


def test_accept_keeps_existing_link(client, trainer):
    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    inv = client.post("/trainer/invitations", headers=trainer).json()["code"]
    client.post(f"/invitations/{inv}/accept", headers=ana)
    linked_at = client.get("/me/trainers", headers=ana).json()[0]["linkedAt"]

    cid = create(client, trainer)
    code = claim_code(client, trainer, cid)["code"]
    assert client.post(f"/claims/{code}/accept", headers=ana).status_code == 200
    trainers = client.get("/me/trainers", headers=ana).json()
    assert len(trainers) == 1 and trainers[0]["linkedAt"] == linked_at


def test_own_claim_and_used(client, trainer):
    cid = create(client, trainer)
    code = claim_code(client, trainer, cid)["code"]
    r = client.post(f"/claims/{code}/accept", headers=trainer)
    assert r.status_code == 422 and err(r) == "own_claim"
    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    assert client.post(f"/claims/{code}/accept", headers=ana).status_code == 200
    other = auth(register(client, email="otro@correo.com", name="Otro"))
    r = client.post(f"/claims/{code}/accept", headers=other)
    assert r.status_code == 410 and err(r) == "claim_used"
    r = client.post("/claims/ZZZZZZZZ/accept", headers=other)
    assert r.status_code == 404 and err(r) == "claim_not_found"
    assert client.post(f"/claims/{code}/accept").status_code == 401


# --- Sin acceso -------------------------------------------------------------


def test_managed_users_cannot_log_in_or_reset_password(client, trainer):
    cid = create(client, trainer)
    # La base no deja darle credenciales a un administrado.
    with pytest.raises(psycopg.errors.CheckViolation):
        sql("UPDATE users SET email = 'luis@correo.com', password_hash = 'x' WHERE id = %s", (cid,))
    rows = sql("SELECT email, password_hash, google_sub FROM users WHERE id = %s", (cid,))
    assert rows == [(None, None, None)]

    r = client.post("/auth/login", json={"email": "luis@correo.com", "password": "12345678"})
    assert r.status_code == 401
    r = client.post("/auth/forgot-password", json={"email": "luis@correo.com"})
    assert r.status_code == 202
    assert sql("SELECT 1 FROM password_reset_tokens") == []
    # Un token de acceso con su id (no se puede obtener) tampoco sirve.
    from app.security import create_access_token

    token, _ = create_access_token(uuid.UUID(cid))
    assert client.get("/me", headers={"Authorization": f"Bearer {token}"}).status_code == 401


# --- Revisión: sincronización, carreras y bordes ------------------------------


def test_sync_pages_never_split_a_group_with_the_same_time(client, user):
    from app.routers.sessions import SYNC_PAGE

    total = SYNC_PAGE + 50
    for _ in range(0, total, 50):
        batch = [make_session() for _ in range(50)]
        r = client.post("/sessions/batch", headers=user, json={"sessions": batch})
        assert {x["status"] for x in r.json()["results"]} == {"created"}
    # Todas con la misma hora: un UPDATE usa el mismo now() en cada fila.
    sql("UPDATE workout_sessions SET title = 'Igual'")
    assert sql("SELECT count(DISTINCT updated_at) FROM workout_sessions") == [(1,)]

    since, seen, calls = "2000-01-01T00:00:00Z", set(), 0
    while True:
        calls += 1
        assert calls <= 5, "la sincronización no avanza"
        body = client.get("/sessions/sync", headers=user, params={"since": since}).json()
        seen |= {s["id"] for s in body["sessions"]}
        since = body["serverTime"]
        if not body["hasMore"]:
            break
    assert len(seen) == total and calls == 2


def test_accept_gives_moved_rows_fresh_distinct_times(client, trainer):
    cid = create(client, trainer)
    with_history(client, trainer, cid)
    client.post(f"{base(cid)}/sessions/batch", headers=trainer,
                json={"sessions": [make_session() for _ in range(3)]})
    code = claim_code(client, trainer, cid)["code"]
    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    # El teléfono de Ana ya sincronizó justo antes de aceptar.
    since = client.get("/sessions/sync", headers=ana,
                       params={"since": "2000-01-01T00:00:00Z"}).json()["serverTime"]
    routines_since = client.get("/routines", headers=ana).json()["serverTime"]
    assert client.post(f"/claims/{code}/accept", headers=ana).status_code == 200

    assert sql("SELECT count(DISTINCT updated_at), count(*) FROM workout_sessions") == [(4, 4)]
    sync = client.get("/sessions/sync", headers=ana, params={"since": since}).json()
    assert len(sync["sessions"]) == 4
    routines = client.get("/routines", headers=ana, params={"since": routines_since}).json()
    assert len(routines["routines"]) == 1


def test_delete_moved_client_says_where_it_went(client, trainer):
    cid = create(client, trainer)
    code = claim_code(client, trainer, cid)["code"]
    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    client.post(f"/claims/{code}/accept", headers=ana)
    r = client.delete(base(cid), headers=trainer)
    assert r.status_code == 410 and err(r) == "client_moved"
    assert r.json()["error"]["clientId"] == me(client, ana)["id"]
    # Nada cambió: Ana sigue vinculada.
    assert len(client.get("/trainer/clients", headers=trainer).json()) == 1
    # Un id que no existe sigue respondiendo 204.
    assert client.delete(base(uuid.uuid4()), headers=trainer).status_code == 204


def test_delete_racing_register_with_claim_ends_the_link_instead(client, trainer):
    cid = create(client, trainer)
    _, sid = with_history(client, trainer, cid)
    code = claim_code(client, trainer, cid)["code"]
    # Un registro con el código, a medias: ya bloqueó el código y al cliente.
    with psycopg.connect(TEST_URL) as tx:
        tx.execute("SELECT 1 FROM client_claims FOR UPDATE")
        tx.execute(
            "UPDATE users SET email = 'luis@correo.com', password_hash = 'x', managed_by = NULL"
            " WHERE id = %s", (cid,))
        tx.execute("UPDATE client_claims SET used_at = now(), used_by = %s", (cid,))
        with ThreadPoolExecutor(max_workers=1) as pool:
            deleting = pool.submit(client.delete, base(cid), headers=trainer)
            time.sleep(0.5)
            assert not deleting.done()
            tx.commit()
            assert deleting.result().status_code == 204
    assert sql("SELECT 1 FROM users WHERE id = %s", (cid,)) == [(1,)]
    assert sql("SELECT 1 FROM workout_sessions WHERE id = %s", (sid,)) == [(1,)]
    assert sql("SELECT used_by FROM client_claims") == [(uuid.UUID(cid),)]
    assert sql("SELECT 1 FROM trainer_clients WHERE ended_at IS NULL") == []
    assert err(client.get(f"/claims/{code}")) == "claim_used"


def test_simultaneous_claim_codes_never_fail(client, trainer):
    cid = create(client, trainer)
    for _ in range(5):
        with ThreadPoolExecutor(max_workers=6) as pool:
            responses = list(pool.map(
                lambda _: client.post(f"{base(cid)}/claim-code", headers=trainer), range(6)))
        assert [r.status_code for r in responses] == [201] * 6
        assert sql("SELECT count(*) FROM client_claims WHERE used_at IS NULL") == [(1,)]
    live = [r.json()["code"] for r in responses
            if client.get(f"/claims/{r.json()['code']}").status_code == 200]
    assert len(live) == 1


def test_repeat_accept_after_trainer_mode_off(client, trainer):
    cid = create(client, trainer)
    with_history(client, trainer, cid)
    code = claim_code(client, trainer, cid)["code"]
    ana = auth(register(client, email="ana@correo.com", name="Ana"))
    first = client.post(f"/claims/{code}/accept", headers=ana)
    assert first.status_code == 200
    client.patch("/me", headers=trainer, json={"isTrainer": False})
    again = client.post(f"/claims/{code}/accept", headers=ana)
    assert again.status_code == 200 and again.json() == first.json()
    # Para cualquier otra cuenta, el código queda dormido como siempre.
    other = auth(register(client, email="otro@correo.com", name="Otro"))
    r = client.post(f"/claims/{code}/accept", headers=other)
    assert r.status_code == 404 and err(r) == "claim_not_found"
