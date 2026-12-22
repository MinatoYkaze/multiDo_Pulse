def test_personal_task_crud_partial_updates_and_isolation(client, make_user, auth_headers):
    alice = make_user("Alice", "alice@example.com")
    bob = make_user("Bob", "bob@example.com")
    ha = auth_headers(alice)
    hb = auth_headers(bob)

    # Reject empty/whitespace title & invalid priority
    assert client.post("/tasks/", json={"title": "   "}, headers=ha).status_code == 422
    assert client.post("/tasks/", json={"title": "Task", "priority": "invalid"}, headers=ha).status_code == 422

    # Creating task with is_completed=True (without completed) must honor is_completed
    created = client.post(
        "/tasks/",
        json={
            "title": "Buy milk",
            "description": "2% organic",
            "is_completed": True,
            "priority": "high",
            "due_date": "2026-12-20T10:00:00Z",
            "estimated_duration": 15,
        },
        headers=ha,
    )
    assert created.status_code == 200
    task = created.json()
    assert task["completed"] is True
    assert task["is_completed"] is True
    assert task["priority"] == "high"
    assert task["estimated_duration"] == 15
    assert task["due_date"] is not None

    # Bob cannot read, update, or delete Alice's task
    tid = task["id"]
    assert client.get(f"/tasks/{tid}", headers=hb).status_code == 404
    assert client.put(f"/tasks/{tid}", json={"completed": False}, headers=hb).status_code == 404
    assert client.delete(f"/tasks/{tid}", headers=hb).status_code == 404

    # Partial PUT/PATCH without title clears due_date when explicitly null
    updated = client.put(
        f"/tasks/{tid}",
        json={"is_completed": False, "due_date": None, "description": None},
        headers=ha,
    )
    assert updated.status_code == 200
    u_data = updated.json()
    assert u_data["title"] == "Buy milk"
    assert u_data["completed"] is False
    assert u_data["due_date"] is None
    assert u_data["description"] == ""

    # List tasks
    listed = client.get("/tasks/", headers=ha)
    assert listed.status_code == 200
    assert len(listed.json()) == 1


def test_personal_subtasks_partial_update_and_cascade_delete(client, make_user, auth_headers):
    alice = make_user("Alice", "alice@example.com")
    bob = make_user("Bob", "bob@example.com")
    ha = auth_headers(alice)
    hb = auth_headers(bob)

    task = client.post("/tasks/", json={"title": "Parent"}, headers=ha).json()
    tid = task["id"]

    # Subtask creation & ownership
    assert client.post(f"/tasks/{tid}/subtasks", json={"title": "Step 1"}, headers=hb).status_code == 404
    sub_res = client.post(f"/tasks/{tid}/subtasks", json={"title": "Step 1"}, headers=ha)
    assert sub_res.status_code == 201
    sid = sub_res.json()["id"]

    # Partial PUT without title works
    toggled = client.put(f"/tasks/subtasks/{sid}", json={"is_completed": True}, headers=ha)
    assert toggled.status_code == 200
    assert toggled.json()["completed"] is True
    assert toggled.json()["title"] == "Step 1"

    # Bob cannot update or delete Alice's subtask
    assert client.put(f"/tasks/subtasks/{sid}", json={"completed": False}, headers=hb).status_code == 404
    assert client.delete(f"/tasks/subtasks/{sid}", headers=hb).status_code == 404

    # Deleting parent task cascades subtasks cleanly
    assert client.delete(f"/tasks/{tid}", headers=ha).status_code == 200
    assert client.get(f"/tasks/{tid}", headers=ha).status_code == 404
    assert client.put(f"/tasks/subtasks/{sid}", json={"completed": False}, headers=ha).status_code == 404
