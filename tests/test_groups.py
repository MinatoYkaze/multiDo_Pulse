from datetime import datetime, timedelta, timezone

from app import models


def test_group_lifecycle_invitations_and_cascade_delete(client, db_session, make_user, auth_headers):
    owner = make_user("Owner", "owner@example.com")
    bob = make_user("Bob", "bob@example.com")
    carol = make_user("Carol", "carol@example.com")
    dave = make_user("Dave", "dave@example.com")

    ho = auth_headers(owner)
    hb = auth_headers(bob)
    hc = auth_headers(carol)
    hd = auth_headers(dave)

    # Create group
    g_res = client.post("/groups/", json={"name": "Alpha", "description": "Core"}, headers=ho)
    assert g_res.status_code == 201
    group = g_res.json()
    gid = group["id"]
    assert group["owner_id"] == owner.id
    assert group["member_count"] == 1

    # Non-owner cannot patch/delete/invite
    assert client.patch(f"/groups/{gid}", json={"name": "Hack"}, headers=hb).status_code == 403
    assert client.delete(f"/groups/{gid}", headers=hb).status_code == 403
    assert client.post(f"/groups/{gid}/invite", json={"email": "carol@example.com"}, headers=hb).status_code == 403

    # Case-insensitive email invite works even with no SMTP config
    inv_bob = client.post(f"/groups/{gid}/invite", json={"email": "BOB@EXAMPLE.COM"}, headers=ho)
    assert inv_bob.status_code == 201
    inv_bob_data = inv_bob.json()
    assert inv_bob_data["group_id"] == gid
    assert inv_bob_data["invited_user_id"] == bob.id
    assert inv_bob_data["group_name"] == "Alpha"
    assert inv_bob_data["inviter_name"] == "Owner"

    # Duplicate active pending invite -> 409
    assert client.post(f"/groups/{gid}/invite", json={"email": "bob@example.com"}, headers=ho).status_code == 409

    # GET /groups/invitations routes correctly (not 422 /{group_id})
    bob_inbox = client.get("/groups/invitations", headers=hb)
    assert bob_inbox.status_code == 200
    assert len(bob_inbox.json()) == 1

    # Carol cannot respond to Bob's invitation
    assert (
        client.patch(
            f"/groups/invitations/{inv_bob_data['id']}/respond",
            json={"status": "accepted"},
            headers=hc,
        ).status_code
        == 403
    )

    # Bob accepts
    acc = client.patch(
        f"/groups/invitations/{inv_bob_data['id']}/respond",
        json={"status": "accepted"},
        headers=hb,
    )
    assert acc.status_code == 200
    assert acc.json()["status"] == "accepted"

    # Invite Carol, Carol rejects, then re-invite Carol and accept
    inv_carol1 = client.post(f"/groups/{gid}/invite", json={"email": "carol@example.com"}, headers=ho).json()
    rej = client.patch(
        f"/groups/invitations/{inv_carol1['id']}/respond",
        json={"status": "rejected"},
        headers=hc,
    )
    assert rej.status_code == 200
    assert rej.json()["status"] == "rejected"

    inv_carol2 = client.post(f"/groups/{gid}/invite", json={"email": "carol@example.com"}, headers=ho)
    assert inv_carol2.status_code == 201
    assert (
        client.patch(
            f"/groups/invitations/{inv_carol2.json()['id']}/respond",
            json={"status": "accepted"},
            headers=hc,
        ).status_code
        == 200
    )

    # 4th member rejected (max 3 members)
    assert client.post(f"/groups/{gid}/invite", json={"email": "dave@example.com"}, headers=ho).status_code == 409
    assert client.get(f"/groups/{gid}/members", headers=hd).status_code == 403

    # Expired invitation is rejected and transitions to expired, allowing re-invite after member leaves
    assert client.post(f"/groups/{gid}/leave", headers=hc).status_code == 200
    exp_inv = models.GroupInvitation(
        group_id=gid,
        email=dave.email,
        invited_user_id=dave.id,
        invited_by=owner.id,
        token="expired-tok-1",
        status=models.InvitationStatus.pending,
        expires_at=datetime.now(timezone.utc) - timedelta(days=1),
    )
    db_session.add(exp_inv)
    db_session.commit()
    db_session.refresh(exp_inv)

    resp_exp = client.patch(
        f"/groups/invitations/{exp_inv.id}/respond",
        json={"status": "accepted"},
        headers=hd,
    )
    assert resp_exp.status_code == 400
    # Owner can now re-invite Dave because old pending invite was expired
    assert client.post(f"/groups/{gid}/invite", json={"email": "dave@example.com"}, headers=ho).status_code == 201

    # Deleting group with members + invitations must cascade cleanly (no IntegrityError)
    del_res = client.delete(f"/groups/{gid}", headers=ho)
    assert del_res.status_code == 200
    assert client.get(f"/groups/{gid}", headers=ho).status_code == 404


def test_group_multi_assignee_tasks_my_assignment_and_subtasks(client, db_session, make_user, auth_headers):
    owner = make_user("Owner", "owner@example.com")
    bob = make_user("Bob", "bob@example.com")
    carol = make_user("Carol", "carol@example.com")

    ho = auth_headers(owner)
    hb = auth_headers(bob)
    hc = auth_headers(carol)

    gid = client.post("/groups/", json={"name": "Sprint", "description": "Q4"}, headers=ho).json()["id"]
    for u, hu in ((bob, hb), (carol, hc)):
        inv = client.post(f"/groups/{gid}/invite", json={"email": u.email}, headers=ho).json()
        client.patch(f"/groups/invitations/{inv['id']}/respond", json={"status": "accepted"}, headers=hu)

    # Empty or non-member assignee_ids rejected
    assert client.post(f"/groups/{gid}/tasks", json={"title": "Bad", "assignee_ids": []}, headers=ho).status_code == 422
    assert client.post(f"/groups/{gid}/tasks", json={"title": "Bad", "assignee_ids": [9999]}, headers=ho).status_code == 400

    # Create task assigned to both Bob and Carol
    t_res = client.post(
        f"/groups/{gid}/tasks",
        json={"title": "Ship release", "assignee_ids": [bob.id, carol.id], "priority": "urgent"},
        headers=ho,
    )
    assert t_res.status_code == 201
    task = t_res.json()
    tid = task["id"]
    assert len(task["assignees"]) == 2
    assert {a["user_id"] for a in task["assignees"]} == {bob.id, carol.id}

    # Both Bob and Carol see it in /tasks and /my-tasks
    assert len(client.get(f"/groups/{gid}/tasks", headers=hb).json()) == 1
    assert len(client.get(f"/groups/{gid}/tasks", headers=hc).json()) == 1
    assert len(client.get(f"/groups/{gid}/my-tasks", headers=hc).json()) == 1

    # Bob marks his assignment complete -> task stays incomplete until Carol completes hers
    b_done = client.patch(f"/groups/{gid}/tasks/{tid}/my-assignment", json={"completed": True}, headers=hb)
    assert b_done.status_code == 200
    assert b_done.json()["completed"] is False

    # Owner (not assigned) cannot call /my-assignment
    assert client.patch(f"/groups/{gid}/tasks/{tid}/my-assignment", json={"completed": True}, headers=ho).status_code == 403

    # Carol marks her assignment complete -> overall task becomes completed
    c_done = client.patch(f"/groups/{gid}/tasks/{tid}/my-assignment", json={"completed": True}, headers=hc)
    assert c_done.status_code == 200
    assert c_done.json()["completed"] is True

    # Member cannot reassign task
    assert (
        client.patch(
            f"/groups/{gid}/tasks/{tid}",
            json={"assignee_ids": [bob.id]},
            headers=hb,
        ).status_code
        == 403
    )

    # Create a second task assigned ONLY to Bob; Carol must NOT access its subtasks
    t2_id = client.post(
        f"/groups/{gid}/tasks",
        json={"title": "Bob Only", "assignee_ids": [bob.id]},
        headers=ho,
    ).json()["id"]

    sub1 = client.post(f"/groups/{gid}/tasks/{tid}/subtasks", json={"title": "Verify build"}, headers=hb)
    assert sub1.status_code == 201
    s1_id = sub1.json()["id"]

    sub2 = client.post(f"/groups/{gid}/tasks/{t2_id}/subtasks", json={"title": "Secret"}, headers=hb)
    assert sub2.status_code == 201
    s2_id = sub2.json()["id"]

    # Carol cannot access Bob-only task subtasks
    assert client.get(f"/groups/{gid}/tasks/{t2_id}/subtasks", headers=hc).status_code == 403
    assert client.patch(f"/groups/{gid}/tasks/subtasks/{s2_id}", json={"completed": True}, headers=hc).status_code == 403

    # Mismatched task_id in nested subtask route must return 404 (not mutate wrong task's subtask!)
    assert client.patch(f"/groups/{gid}/tasks/{t2_id}/subtasks/{s1_id}", json={"completed": True}, headers=hb).status_code == 404
    assert client.delete(f"/groups/{gid}/tasks/{t2_id}/subtasks/{s1_id}", headers=hb).status_code == 404

    # Removing Bob rebalances Bob-only task to owner cleanly
    assert client.delete(f"/groups/{gid}/members/{bob.id}", headers=ho).status_code == 200
    t2_after = client.get(f"/groups/{gid}/tasks/{t2_id}", headers=ho).json()
    assert t2_after["assigned_to"] == owner.id

    # Sole owner cannot leave or be removed
    assert client.post(f"/groups/{gid}/leave", headers=ho).status_code == 400
    assert client.delete(f"/groups/{gid}/members/{owner.id}", headers=ho).status_code == 400

    # Owner updates due_date, clears due_date=null, and reassigns via assignee_ids
    set_due = client.patch(
        f"/groups/{gid}/tasks/{t2_id}",
        json={"due_date": "2026-12-25T10:00:00Z", "assignee_ids": [carol.id]},
        headers=ho,
    )
    assert set_due.status_code == 200
    assert set_due.json()["due_date"] is not None
    assert [a["user_id"] for a in set_due.json()["assignees"]] == [carol.id]

    clr_due = client.patch(
        f"/groups/{gid}/tasks/{t2_id}",
        json={"due_date": None},
        headers=ho,
    )
    assert clr_due.status_code == 200
    assert clr_due.json()["due_date"] is None


def test_legacy_token_invitation_accept(client, make_user, auth_headers):
    owner = make_user("Owner", "owner2@example.com")
    bob = make_user("Bob", "bob2@example.com")
    ho = auth_headers(owner)
    hb = auth_headers(bob)

    gid = client.post("/groups/", json={"name": "Legacy", "description": "Token"}, headers=ho).json()["id"]
    inv = client.post(f"/groups/{gid}/invite", json={"email": bob.email}, headers=ho).json()
    token = inv["token"]

    acc = client.post(f"/groups/invitations/{token}/accept", headers=hb)
    assert acc.status_code == 200
    assert len(client.get(f"/groups/{gid}/members", headers=hb).json()) == 2


def test_invitation_role_assignment_and_permissions(client, db_session, make_user, auth_headers):
    owner = make_user("Owner", "owner_role@example.com")
    admin_user = make_user("AdminUser", "admin_role@example.com")
    member_user = make_user("MemberUser", "member_role@example.com")
    default_user = make_user("DefaultUser", "default_role@example.com")
    other_user = make_user("OtherUser", "other_role@example.com")

    ho = auth_headers(owner)
    ha = auth_headers(admin_user)
    hm = auth_headers(member_user)
    hd = auth_headers(default_user)

    gid = client.post("/groups/", json={"name": "RoleTest", "description": "Roles"}, headers=ho).json()["id"]

    # 1. Owner cannot invite another Owner through invitations
    owner_inv = client.post(
        f"/groups/{gid}/invite",
        json={"email": other_user.email, "role": "owner"},
        headers=ho,
    )
    assert owner_inv.status_code == 400

    # 2. Owner invites a user as Admin -> persisted and accepted as Admin
    admin_inv = client.post(
        f"/groups/{gid}/invite",
        json={"email": admin_user.email, "role": "admin"},
        headers=ho,
    )
    assert admin_inv.status_code == 201
    assert admin_inv.json()["role"] == "admin"

    admin_acc = client.patch(
        f"/groups/invitations/{admin_inv.json()['id']}/respond",
        json={"status": "accepted"},
        headers=ha,
    )
    assert admin_acc.status_code == 200
    assert admin_acc.json()["role"] == "admin"

    # 3. Admin cannot invite users
    assert (
        client.post(
            f"/groups/{gid}/invite",
            json={"email": other_user.email, "role": "member"},
            headers=ha,
        ).status_code
        == 403
    )

    # 4. Owner invites a user as Member -> persisted and accepted as Member
    member_inv = client.post(
        f"/groups/{gid}/invite",
        json={"email": member_user.email, "role": "member"},
        headers=ho,
    )
    assert member_inv.status_code == 201
    assert member_inv.json()["role"] == "member"

    member_acc = client.patch(
        f"/groups/invitations/{member_inv.json()['id']}/respond",
        json={"status": "accepted"},
        headers=hm,
    )
    assert member_acc.status_code == 200
    assert member_acc.json()["role"] == "member"

    # 5. Member cannot invite users
    assert (
        client.post(
            f"/groups/{gid}/invite",
            json={"email": other_user.email, "role": "member"},
            headers=hm,
        ).status_code
        == 403
    )

    # Verify final group membership roles
    members = {m["user_id"]: m["role"] for m in client.get(f"/groups/{gid}/members", headers=ho).json()}
    assert members[owner.id] == "owner"
    assert members[admin_user.id] == "admin"
    assert members[member_user.id] == "member"

    # 6. Missing role defaults to Member (test in a second group due to 3-member cap)
    gid2 = client.post("/groups/", json={"name": "RoleDefault", "description": "Default"}, headers=ho).json()["id"]
    default_inv = client.post(
        f"/groups/{gid2}/invite",
        json={"email": default_user.email},
        headers=ho,
    )
    assert default_inv.status_code == 201
    assert default_inv.json()["role"] == "member"

    default_acc = client.patch(
        f"/groups/invitations/{default_inv.json()['id']}/respond",
        json={"status": "accepted"},
        headers=hd,
    )
    assert default_acc.status_code == 200
    members2 = {m["user_id"]: m["role"] for m in client.get(f"/groups/{gid2}/members", headers=ho).json()}
    assert members2[default_user.id] == "member"


