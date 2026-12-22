"""
Collaborative groups/workspaces, membership, invitations, and group tasks router (`/groups`).

Enforces:
- Role-based access control (`owner` > `admin` > `member`).
- Maximum group size cap (`_MAX_GROUP_MEMBERS = 3`).
- Invitation lifecycle (`pending` -> `accepted` / `rejected` / `expired`) with
  optional SMTP email notifications via `send_group_invitation`.
- Group tasks, multi-assignee completion tracking, and nested group subtasks.
"""

import os
import secrets
from datetime import datetime, timedelta, timezone
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import case, exists, func
from sqlalchemy.orm import Session, joinedload, selectinload

from app.models import InvitationStatus, Role
from app.services.email_service import is_email_configured, send_group_invitation
from .. import database, models, schemas
from ..auth import get_current_user

router = APIRouter(
    prefix="/groups",
    tags=["Groups"],
)

_MAX_GROUP_MEMBERS = 3
_VALID_PRIORITIES = {"low", "medium", "high", "urgent"}


def _as_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _commit_or_rollback(db: Session) -> None:
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise


def _normalize_priority(raw: object) -> str:
    if raw is None:
        return "medium"
    val = getattr(raw, "value", raw)
    cleaned = str(val).strip().lower()
    return cleaned if cleaned in _VALID_PRIORITIES else "medium"


def _to_group_responses(db: Session, groups: List[models.Groups]) -> List[schemas.GroupPost]:
    if not groups:
        return []
    group_ids = [g.id for g in groups]

    member_rows = (
        db.query(models.Members.group_id, func.count(models.Members.id))
        .filter(models.Members.group_id.in_(group_ids))
        .group_by(models.Members.group_id)
        .all()
    )
    member_counts = {gid: cnt for gid, cnt in member_rows}

    task_rows = (
        db.query(
            models.GroupTask.group_id,
            func.count(models.GroupTask.id),
            func.coalesce(
                func.sum(case((models.GroupTask.completed.is_(True), 1), else_=0)),
                0,
            ),
        )
        .filter(models.GroupTask.group_id.in_(group_ids))
        .group_by(models.GroupTask.group_id)
        .all()
    )
    task_counts = {gid: (total, int(done or 0)) for gid, total, done in task_rows}

    result = []
    for g in groups:
        total, done = task_counts.get(g.id, (0, 0))
        result.append(
            schemas.GroupPost(
                id=g.id,
                name=g.name,
                description=g.description or "",
                created_at=g.created_at,
                owner_id=g.owners_id,
                owners_id=g.owners_id,
                member_count=member_counts.get(g.id, 0),
                task_count=total,
                completed_task_count=done,
            )
        )
    return result


def _to_group_response(db: Session, group: models.Groups) -> schemas.GroupPost:
    return _to_group_responses(db, [group])[0]


def _to_invitation_response(inv: models.GroupInvitation) -> schemas.InGroupInvitationResponse:
    group_name = inv.group.name if inv.group else None
    inviter_name = inv.inviter.username if inv.inviter else None
    inviter_email = inv.inviter.email if inv.inviter else None
    return schemas.InGroupInvitationResponse(
        id=inv.id,
        group_id=inv.group_id,
        invited_user_id=inv.invited_user_id,
        invited_by=inv.invited_by,
        email=inv.email,
        token=inv.token,
        role=inv.role or Role.member,
        status=inv.status,
        created_at=inv.created_at,
        responded_at=inv.responded_at,
        expires_at=inv.expires_at,
        group_name=group_name,
        inviter_name=inviter_name,
        inviter_email=inviter_email,
    )


def _to_group_subtask_response(s: models.GroupSubtask) -> schemas.GroupSubtaskResponse:
    done = bool(s.completed)
    return schemas.GroupSubtaskResponse(
        id=s.id,
        task_id=s.group_task_id,
        group_task_id=s.group_task_id,
        title=s.title,
        description=s.description,
        completed=done,
        is_completed=done,
        due_date=s.due_date,
        created_at=s.created_at,
    )


def _to_group_task_response(db: Session, task: models.GroupTask) -> schemas.GroupTaskResponse:
    links = sorted(getattr(task, "assignee_links", None) or [], key=lambda a: a.id)
    assignees: List[schemas.GroupAssigneeResponse] = []
    for link in links:
        uname = link.user.username if link.user else ""
        assignees.append(
            schemas.GroupAssigneeResponse(
                user_id=link.user_id,
                username=uname,
                completed=bool(link.completed),
                assigned_at=link.assigned_at,
            )
        )

    if not assignees and task.assigned_to is not None:
        legacy_user = db.query(models.Users).filter(models.Users.id == task.assigned_to).first()
        assignees.append(
            schemas.GroupAssigneeResponse(
                user_id=task.assigned_to,
                username=legacy_user.username if legacy_user else "",
                completed=bool(task.completed),
                assigned_at=task.created_at,
            )
        )

    primary_assigned = task.assigned_to or (assignees[0].user_id if assignees else None)
    names = [a.username for a in assignees if a.username]
    assignee_name = ", ".join(names) if names else None
    sorted_subtasks = sorted(getattr(task, "subtasks", None) or [], key=lambda s: s.id)
    done = bool(task.completed)

    return schemas.GroupTaskResponse(
        id=task.id,
        title=task.title,
        description=task.description,
        completed=done,
        is_completed=done,
        priority=_normalize_priority(task.priority),
        due_date=task.due_date,
        group_id=task.group_id,
        assigned_to=primary_assigned,
        assignee_name=assignee_name,
        assignees=assignees,
        created_by=task.created_by,
        created_at=task.created_at,
        updated_at=task.updated_at,
        subtasks=[_to_group_subtask_response(s) for s in sorted_subtasks],
    )


def _require_group_and_member(
    db: Session,
    group_id: int,
    user_id: int,
) -> tuple[models.Groups, models.Members]:
    group = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")
    member = (
        db.query(models.Members)
        .filter(models.Members.group_id == group_id, models.Members.user_id == user_id)
        .first()
    )
    if not member:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="You are not a member of this group")
    return group, member


def _is_group_owner(group: models.Groups, user_id: int, member: Optional[models.Members] = None) -> bool:
    if group.owners_id == user_id:
        return True
    return member is not None and member.role == Role.owner


def _is_user_assigned_to_task(task: models.GroupTask, user_id: int) -> bool:
    if task.assigned_to == user_id:
        return True
    return any(link.user_id == user_id for link in (task.assignee_links or []))


def _rebalance_removed_member_tasks(db: Session, group: models.Groups, removed_user_id: int) -> None:
    db.query(models.GroupTaskAssignee).filter(
        models.GroupTaskAssignee.user_id == removed_user_id,
        models.GroupTaskAssignee.group_task_id.in_(
            db.query(models.GroupTask.id).filter(models.GroupTask.group_id == group.id)
        ),
    ).delete(synchronize_session=False)

    affected_tasks = (
        db.query(models.GroupTask)
        .options(selectinload(models.GroupTask.assignee_links))
        .filter(
            models.GroupTask.group_id == group.id,
            models.GroupTask.assigned_to == removed_user_id,
        )
        .all()
    )
    for task in affected_tasks:
        remaining_ids = [link.user_id for link in task.assignee_links if link.user_id != removed_user_id]
        if remaining_ids:
            task.assigned_to = remaining_ids[0]
        else:
            task.assigned_to = group.owners_id
            db.add(
                models.GroupTaskAssignee(
                    group_task_id=task.id,
                    user_id=group.owners_id,
                    completed=bool(task.completed),
                )
            )


def _validate_group_assignees(
    db: Session,
    group_id: int,
    candidate_ids: List[int],
) -> List[int]:
    unique_ids = list(dict.fromkeys(candidate_ids))
    if not unique_ids:
        raise HTTPException(
            status_code=422,
            detail="At least one assignee is required",
        )
    valid_rows = (
        db.query(models.Members.user_id)
        .filter(
            models.Members.group_id == group_id,
            models.Members.user_id.in_(unique_ids),
        )
        .all()
    )
    valid_set = {row[0] for row in valid_rows}
    if len(valid_set) != len(unique_ids):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="User is not a member of this group",
        )
    return unique_ids


# ───────────────────────── Groups CRUD ─────────────────────────


@router.post("/", status_code=status.HTTP_201_CREATED, response_model=schemas.GroupPost)
def create_group(
    posts: schemas.Group,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    added = models.Groups(
        name=posts.name,
        description=posts.description or "",
        owners_id=current_user["id"],
    )
    db.add(added)
    db.flush()
    owner_member = models.Members(
        group_id=added.id,
        user_id=current_user["id"],
        role=Role.owner,
    )
    db.add(owner_member)
    _commit_or_rollback(db)
    db.refresh(added)
    return _to_group_response(db, added)


@router.get("/", status_code=status.HTTP_200_OK, response_model=List[schemas.GroupPost])
def get_groups(
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    uid = current_user["id"]
    is_member_expr = exists().where(
        (models.Members.group_id == models.Groups.id) & (models.Members.user_id == uid)
    )
    getting = (
        db.query(models.Groups)
        .filter((models.Groups.owners_id == uid) | is_member_expr)
        .order_by(models.Groups.id.desc())
        .all()
    )
    return _to_group_responses(db, getting)


# ───────────────────────── Invitations (placed before /{group_id}) ─────────────────────────


@router.get("/invitations", status_code=status.HTTP_200_OK, response_model=List[schemas.InGroupInvitationResponse])
def get_invitations(
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    user = db.query(models.Users).filter(models.Users.id == current_user["id"]).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="User not found")

    invitations = (
        db.query(models.GroupInvitation)
        .options(
            joinedload(models.GroupInvitation.group),
            joinedload(models.GroupInvitation.inviter),
        )
        .filter(
            (models.GroupInvitation.invited_user_id == user.id)
            | (func.lower(models.GroupInvitation.email) == user.email.lower())
        )
        .order_by(models.GroupInvitation.created_at.desc(), models.GroupInvitation.id.desc())
        .all()
    )

    now = datetime.now(timezone.utc)
    changed = False
    for inv in invitations:
        if inv.invited_user_id is None:
            inv.invited_user_id = user.id
            changed = True
        if inv.status == InvitationStatus.pending and _as_utc(inv.expires_at) <= now:
            inv.status = InvitationStatus.expired
            changed = True
    if changed:
        _commit_or_rollback(db)

    return [_to_invitation_response(inv) for inv in invitations]


@router.patch(
    "/invitations/{invitation_id}/respond",
    status_code=status.HTTP_200_OK,
    response_model=schemas.InGroupInvitationResponse,
)
def respond_to_invitation(
    invitation_id: int,
    payload: schemas.GroupInvitationRespond,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    if payload.status not in (InvitationStatus.accepted, InvitationStatus.rejected):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invitation response status must be 'accepted' or 'rejected'",
        )

    inv = (
        db.query(models.GroupInvitation)
        .options(
            joinedload(models.GroupInvitation.group),
            joinedload(models.GroupInvitation.inviter),
        )
        .filter(models.GroupInvitation.id == invitation_id)
        .first()
    )
    if not inv:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invitation not found")

    user = db.query(models.Users).filter(models.Users.id == current_user["id"]).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="User not found")

    is_recipient = (
        inv.invited_user_id == user.id
        or user.email.strip().lower() == inv.email.strip().lower()
    )
    if not is_recipient:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="You are not authorized to respond to this invitation")

    if inv.status != InvitationStatus.pending:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invitation is no longer pending.")

    now = datetime.now(timezone.utc)
    if _as_utc(inv.expires_at) <= now:
        inv.status = InvitationStatus.expired
        _commit_or_rollback(db)
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invitation has expired")

    if payload.status == InvitationStatus.rejected:
        inv.status = InvitationStatus.rejected
        inv.responded_at = now
        if inv.invited_user_id is None:
            inv.invited_user_id = user.id
        _commit_or_rollback(db)
        db.refresh(inv)
        return _to_invitation_response(inv)

    existing_member = (
        db.query(models.Members)
        .filter(
            models.Members.group_id == inv.group_id,
            models.Members.user_id == user.id,
        )
        .first()
    )
    if existing_member:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="User is already a member of this group.")

    people = db.query(models.Members).filter(models.Members.group_id == inv.group_id).count()
    if people >= _MAX_GROUP_MEMBERS:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Only group of 3 people are allowed")

    assigned_role = inv.role if inv.role in (Role.member, Role.admin) else Role.member
    new_member = models.Members(
        group_id=inv.group_id,
        user_id=user.id,
        role=assigned_role,
    )
    db.add(new_member)
    inv.status = InvitationStatus.accepted
    inv.responded_at = now
    if inv.invited_user_id is None:
        inv.invited_user_id = user.id
    _commit_or_rollback(db)
    db.refresh(inv)
    return _to_invitation_response(inv)


@router.get("/invitations/{token}/accept", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
@router.post("/invitations/{token}/accept", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def accept_invitation(
    token: str,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    inv = db.query(models.GroupInvitation).filter(models.GroupInvitation.token == token).first()
    if not inv:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invitation not found")
    if inv.status != InvitationStatus.pending:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invitation is no longer pending.")

    now = datetime.now(timezone.utc)
    if _as_utc(inv.expires_at) <= now:
        inv.status = InvitationStatus.expired
        _commit_or_rollback(db)
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invitation has expired")

    user = db.query(models.Users).filter(models.Users.id == current_user["id"]).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="User not found")
    if user.email.strip().lower() != inv.email.strip().lower():
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="This invitation belongs to a different email address",
        )

    existing_member = (
        db.query(models.Members)
        .filter(
            models.Members.group_id == inv.group_id,
            models.Members.user_id == user.id,
        )
        .first()
    )
    if existing_member:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="User is already a member of this group.")

    people = db.query(models.Members).filter(models.Members.group_id == inv.group_id).count()
    if people >= _MAX_GROUP_MEMBERS:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Only group of 3 people are allowed")

    assigned_role = inv.role if inv.role in (Role.member, Role.admin) else Role.member
    new_member = models.Members(
        group_id=inv.group_id,
        user_id=user.id,
        role=assigned_role,
    )
    db.add(new_member)
    inv.status = InvitationStatus.accepted
    inv.responded_at = now
    if inv.invited_user_id is None:
        inv.invited_user_id = user.id
    _commit_or_rollback(db)
    return {"message": "Invitation accepted successfully."}


# ───────────────────────── Single Group CRUD ─────────────────────────


@router.get("/{group_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupPost)
def getting_post(
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    post = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not post:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")
    is_member = (
        db.query(models.Members)
        .filter(
            models.Members.group_id == group_id,
            models.Members.user_id == current_user["id"],
        )
        .first()
    )
    if post.owners_id != current_user["id"] and not is_member:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Not authorized to view this group")
    return _to_group_response(db, post)


@router.patch("/{group_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupPost)
def updated_group(
    group_id: int,
    posts: schemas.UpdateGroup,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    updates = posts.model_dump(exclude_unset=True)
    if not updates:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="No fields provided for update",
        )

    group = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")
    if group.owners_id != current_user["id"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only the group owner can update this group")

    if "name" in updates and updates["name"] is not None:
        group.name = updates["name"]
    if "description" in updates:
        group.description = updates["description"] or ""

    _commit_or_rollback(db)
    db.refresh(group)
    return _to_group_response(db, group)


@router.delete("/{group_id}", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def delete(
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group not found")
    if group.owners_id != current_user["id"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only the group owner can delete this group")
    db.delete(group)
    _commit_or_rollback(db)
    return {"message": "Deleted the group successfully"}


@router.post("/{group_id}/invite", status_code=status.HTTP_201_CREATED, response_model=schemas.InGroupInvitationResponse)
def send_invite(
    invite: schemas.GroupInvitationBase,
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group doesn't exist")
    if group.owners_id != current_user["id"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only the group owner can send invitations")

    invite_role = invite.role or Role.member
    if invite_role == Role.owner:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Cannot invite a user with owner role")

    invite_email = invite.email.strip().lower()
    user = db.query(models.Users).filter(func.lower(models.Users.email) == invite_email).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User does not exist")
    if user.id == current_user["id"]:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="You cannot invite yourself")

    existing_member = (
        db.query(models.Members)
        .filter(models.Members.group_id == group_id, models.Members.user_id == user.id)
        .first()
    )
    if existing_member:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="User already exists in the group")

    now = datetime.now(timezone.utc)
    pending_invites = (
        db.query(models.GroupInvitation)
        .filter(
            models.GroupInvitation.group_id == group_id,
            func.lower(models.GroupInvitation.email) == invite_email,
            models.GroupInvitation.status == InvitationStatus.pending,
        )
        .all()
    )
    for pending in pending_invites:
        if _as_utc(pending.expires_at) <= now:
            pending.status = InvitationStatus.expired
        else:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Invitation already sent")

    people = db.query(models.Members).filter(models.Members.group_id == group_id).count()
    if people >= _MAX_GROUP_MEMBERS:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Only group of 3 people are allowed")

    token = secrets.token_urlsafe(32)
    expires_at = now + timedelta(days=7)
    invite_obj = models.GroupInvitation(
        group_id=group_id,
        email=user.email,
        invited_user_id=user.id,
        invited_by=current_user["id"],
        token=token,
        role=invite_role,
        expires_at=expires_at,
    )
    db.add(invite_obj)
    _commit_or_rollback(db)
    db.refresh(invite_obj)

    if is_email_configured():
        base_url = (os.getenv("PUBLIC_BASE_URL") or "https://taskflow-api-v1-225t.onrender.com").rstrip("/")
        accept_url = f"{base_url}/groups/invitations/{token}/accept"
        try:
            inviter = db.query(models.Users).filter(models.Users.id == current_user["id"]).first()
            if inviter:
                send_group_invitation(
                    to_email=user.email,
                    inviter_email=inviter.email,
                    group_name=group.name,
                    accept_url=accept_url,
                )
        except Exception as e:
            print(f"[Group Invite Email Notice] Email delivery skipped/failed: {e}")

    return _to_invitation_response(invite_obj)


# ───────────────────────── Members ─────────────────────────


@router.get("/{group_id}/members", status_code=status.HTTP_200_OK, response_model=List[schemas.GroupMemberResponse])
def get_group_members(
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    _require_group_and_member(db, group_id, current_user["id"])

    rows = (
        db.query(
            models.Users.id,
            models.Users.username,
            models.Users.email,
            models.Members.role,
            models.Members.joined_at,
        )
        .join(models.Members, models.Users.id == models.Members.user_id)
        .filter(models.Members.group_id == group_id)
        .order_by(models.Members.id.asc())
        .all()
    )

    return [
        schemas.GroupMemberResponse(
            id=row.id,
            user_id=row.id,
            group_id=group_id,
            username=row.username,
            email=row.email,
            role=row.role,
            joined_at=row.joined_at,
        )
        for row in rows
    ]


@router.post("/{group_id}/leave", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def leave_group(
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group does not exist")

    member = (
        db.query(models.Members)
        .filter(
            models.Members.group_id == group_id,
            models.Members.user_id == current_user["id"],
        )
        .first()
    )
    if not member:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="You are not a member of this group")

    if _is_group_owner(group, current_user["id"], member):
        owner_count = (
            db.query(models.Members)
            .filter(
                models.Members.group_id == group_id,
                models.Members.role == Role.owner,
            )
            .count()
        )
        if owner_count <= 1 or group.owners_id == current_user["id"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Group owner cannot leave the group if they are the only owner",
            )

    _rebalance_removed_member_tasks(db, group, current_user["id"])
    db.delete(member)
    _commit_or_rollback(db)
    return {"message": "Successfully left the group"}


@router.delete("/{group_id}/members/{user_id}", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def remove_group_member(
    group_id: int,
    user_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group = db.query(models.Groups).filter(models.Groups.id == group_id).first()
    if not group:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Group does not exist")

    current_member = (
        db.query(models.Members)
        .filter(
            models.Members.group_id == group_id,
            models.Members.user_id == current_user["id"],
        )
        .first()
    )
    if not current_member or not _is_group_owner(group, current_user["id"], current_member):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only the group owner can remove members")

    target_member = (
        db.query(models.Members)
        .filter(
            models.Members.group_id == group_id,
            models.Members.user_id == user_id,
        )
        .first()
    )
    if not target_member:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Target user is not a member of this group")

    if target_member.role == Role.owner or user_id == group.owners_id:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Cannot remove group owner")

    _rebalance_removed_member_tasks(db, group, user_id)
    db.delete(target_member)
    _commit_or_rollback(db)
    return {"message": "Member removed successfully"}


# ───────────────────────── Group Tasks ─────────────────────────


@router.post("/{group_id}/tasks", status_code=status.HTTP_201_CREATED, response_model=schemas.GroupTaskResponse)
def make_tasks(
    group_id: int,
    posts: schemas.GroupTasksCreate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group, _ = _require_group_and_member(db, group_id, current_user["id"])
    if group.owners_id != current_user["id"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only the group owner can create tasks.")

    if posts.assignee_ids is not None:
        raw_assignees = posts.assignee_ids
    elif posts.assigned_to is not None:
        raw_assignees = [posts.assigned_to]
    else:
        raw_assignees = [current_user["id"]]

    assignee_ids = _validate_group_assignees(db, group_id, raw_assignees)

    task = models.GroupTask(
        title=posts.title,
        description=posts.description,
        priority=_normalize_priority(posts.priority),
        due_date=posts.due_date,
        group_id=group_id,
        assigned_to=assignee_ids[0],
        created_by=current_user["id"],
    )
    db.add(task)
    db.flush()

    for uid in assignee_ids:
        db.add(
            models.GroupTaskAssignee(
                group_task_id=task.id,
                user_id=uid,
                completed=False,
            )
        )

    _commit_or_rollback(db)
    created = (
        db.query(models.GroupTask)
        .options(
            selectinload(models.GroupTask.assignee_links).selectinload(models.GroupTaskAssignee.user),
            selectinload(models.GroupTask.subtasks),
        )
        .filter(models.GroupTask.id == task.id)
        .first()
    )
    return _to_group_task_response(db, created)


@router.get("/{group_id}/tasks", status_code=status.HTTP_200_OK, response_model=List[schemas.GroupTaskResponse])
def get_group_tasks(
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group, _ = _require_group_and_member(db, group_id, current_user["id"])

    query = (
        db.query(models.GroupTask)
        .options(
            selectinload(models.GroupTask.assignee_links).selectinload(models.GroupTaskAssignee.user),
            selectinload(models.GroupTask.subtasks),
        )
        .filter(models.GroupTask.group_id == group_id)
    )
    if group.owners_id != current_user["id"]:
        uid = current_user["id"]
        assigned_via_link = exists().where(
            (models.GroupTaskAssignee.group_task_id == models.GroupTask.id)
            & (models.GroupTaskAssignee.user_id == uid)
        )
        query = query.filter((models.GroupTask.assigned_to == uid) | assigned_via_link)

    tasks = query.order_by(models.GroupTask.id.desc()).all()
    return [_to_group_task_response(db, t) for t in tasks]


@router.get("/{group_id}/my-tasks", status_code=status.HTTP_200_OK, response_model=List[schemas.GroupTaskResponse])
def get_my_tasks(
    group_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    _require_group_and_member(db, group_id, current_user["id"])
    uid = current_user["id"]
    assigned_via_link = exists().where(
        (models.GroupTaskAssignee.group_task_id == models.GroupTask.id)
        & (models.GroupTaskAssignee.user_id == uid)
    )
    tasks = (
        db.query(models.GroupTask)
        .options(
            selectinload(models.GroupTask.assignee_links).selectinload(models.GroupTaskAssignee.user),
            selectinload(models.GroupTask.subtasks),
        )
        .filter(
            models.GroupTask.group_id == group_id,
            (models.GroupTask.assigned_to == uid) | assigned_via_link,
        )
        .order_by(models.GroupTask.id.desc())
        .all()
    )
    return [_to_group_task_response(db, t) for t in tasks]


@router.get("/{group_id}/tasks/{task_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupTaskResponse)
def get_group_task(
    group_id: int,
    task_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group, _ = _require_group_and_member(db, group_id, current_user["id"])

    task = (
        db.query(models.GroupTask)
        .options(
            selectinload(models.GroupTask.assignee_links).selectinload(models.GroupTaskAssignee.user),
            selectinload(models.GroupTask.subtasks),
        )
        .filter(models.GroupTask.id == task_id, models.GroupTask.group_id == group_id)
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found in this group")

    if group.owners_id != current_user["id"] and not _is_user_assigned_to_task(task, current_user["id"]):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="You are not authorized to view this task")

    return _to_group_task_response(db, task)


@router.patch("/{group_id}/tasks/{task_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupTaskResponse)
def update_group_task(
    group_id: int,
    task_id: int,
    task_update: schemas.GroupTaskUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group, _ = _require_group_and_member(db, group_id, current_user["id"])

    task = (
        db.query(models.GroupTask)
        .options(
            selectinload(models.GroupTask.assignee_links).selectinload(models.GroupTaskAssignee.user),
            selectinload(models.GroupTask.subtasks),
        )
        .filter(models.GroupTask.id == task_id, models.GroupTask.group_id == group_id)
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found in this group")

    uid = current_user["id"]
    is_owner = group.owners_id == uid
    is_assigned = _is_user_assigned_to_task(task, uid)
    if not is_owner and not is_assigned:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="You are not authorized to update this task")

    fields = task_update.model_fields_set
    current_assignee_ids = [link.user_id for link in task.assignee_links] or (
        [task.assigned_to] if task.assigned_to is not None else []
    )

    requested_assignees: Optional[List[int]] = None
    if "assignee_ids" in fields and task_update.assignee_ids is not None:
        requested_assignees = list(dict.fromkeys(task_update.assignee_ids))
    elif "assigned_to" in fields and task_update.assigned_to is not None:
        requested_assignees = [task_update.assigned_to]

    if requested_assignees is not None:
        if not is_owner and requested_assignees != current_assignee_ids:
            raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Members cannot reassign tasks")
        if is_owner:
            validated_ids = _validate_group_assignees(db, group_id, requested_assignees)
            existing_by_uid = {link.user_id: link for link in task.assignee_links}
            for link in list(task.assignee_links):
                if link.user_id not in validated_ids:
                    db.delete(link)
            for aid in validated_ids:
                if aid not in existing_by_uid:
                    db.add(
                        models.GroupTaskAssignee(
                            group_task_id=task.id,
                            user_id=aid,
                            completed=False,
                        )
                    )
            task.assigned_to = validated_ids[0]
            db.flush()
            db.expire(task, ["assignee_links"])

    if "title" in fields and task_update.title is not None:
        task.title = task_update.title
    if "description" in fields:
        task.description = task_update.description
    if "priority" in fields and task_update.priority is not None:
        task.priority = _normalize_priority(task_update.priority)
    if "due_date" in fields:
        task.due_date = task_update.due_date

    completed_val: Optional[bool] = None
    if "completed" in fields and task_update.completed is not None:
        completed_val = bool(task_update.completed)
    elif "is_completed" in fields and task_update.is_completed is not None:
        completed_val = bool(task_update.is_completed)

    if completed_val is not None:
        task.completed = completed_val
        for link in task.assignee_links:
            if is_owner or link.user_id == uid:
                link.completed = completed_val

    _commit_or_rollback(db)
    db.refresh(task)
    return _to_group_task_response(db, task)


@router.patch(
    "/{group_id}/tasks/{task_id}/my-assignment",
    status_code=status.HTTP_200_OK,
    response_model=schemas.GroupTaskResponse,
)
def update_my_group_task_assignment(
    group_id: int,
    task_id: int,
    payload: schemas.GroupTaskAssignmentUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    _require_group_and_member(db, group_id, current_user["id"])

    task = (
        db.query(models.GroupTask)
        .options(
            selectinload(models.GroupTask.assignee_links).selectinload(models.GroupTaskAssignee.user),
            selectinload(models.GroupTask.subtasks),
        )
        .filter(models.GroupTask.id == task_id, models.GroupTask.group_id == group_id)
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found in this group")

    uid = current_user["id"]
    if not _is_user_assigned_to_task(task, uid):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="You are not assigned to this task")

    my_link = next((link for link in task.assignee_links if link.user_id == uid), None)
    if my_link is None:
        my_link = models.GroupTaskAssignee(
            group_task_id=task.id,
            user_id=uid,
            completed=bool(payload.completed),
        )
        db.add(my_link)
        db.flush()
    else:
        my_link.completed = bool(payload.completed)
        db.flush()

    db.flush()
    db.expire(task, ["assignee_links"])
    if task.assignee_links:
        task.completed = all(bool(link.completed) for link in task.assignee_links)
    else:
        task.completed = bool(payload.completed)

    _commit_or_rollback(db)
    db.refresh(task)
    return _to_group_task_response(db, task)


@router.delete("/{group_id}/tasks/{task_id}", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def delete_group_task(
    group_id: int,
    task_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    group, _ = _require_group_and_member(db, group_id, current_user["id"])

    task = (
        db.query(models.GroupTask)
        .filter(models.GroupTask.id == task_id, models.GroupTask.group_id == group_id)
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found in this group")

    if group.owners_id != current_user["id"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only the group owner can delete tasks")

    db.delete(task)
    _commit_or_rollback(db)
    return {"message": "Task deleted successfully"}


# ───────────────────────── Group Subtasks ─────────────────────────


def _require_task_access_for_subtasks(
    db: Session,
    group_id: int,
    task_id: int,
    user_id: int,
) -> models.GroupTask:
    group, _ = _require_group_and_member(db, group_id, user_id)
    task = (
        db.query(models.GroupTask)
        .options(selectinload(models.GroupTask.assignee_links))
        .filter(models.GroupTask.id == task_id, models.GroupTask.group_id == group_id)
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found in this group")
    if group.owners_id != user_id and not _is_user_assigned_to_task(task, user_id):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You are not authorized to access subtasks for this task",
        )
    return task


@router.get("/{group_id}/tasks/{task_id}/subtasks", status_code=status.HTTP_200_OK, response_model=List[schemas.GroupSubtaskResponse])
def get_group_subtasks(
    group_id: int,
    task_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    _require_task_access_for_subtasks(db, group_id, task_id, current_user["id"])
    subtasks = (
        db.query(models.GroupSubtask)
        .filter(models.GroupSubtask.group_task_id == task_id)
        .order_by(models.GroupSubtask.id.asc())
        .all()
    )
    return [_to_group_subtask_response(s) for s in subtasks]


@router.post("/{group_id}/tasks/{task_id}/subtasks", status_code=status.HTTP_201_CREATED, response_model=schemas.GroupSubtaskResponse)
def create_group_subtask(
    group_id: int,
    task_id: int,
    post: schemas.GroupSubtaskCreate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    _require_task_access_for_subtasks(db, group_id, task_id, current_user["id"])

    completed_val = False
    fields = post.model_fields_set
    if "completed" in fields and post.completed is not None:
        completed_val = bool(post.completed)
    elif "is_completed" in fields and post.is_completed is not None:
        completed_val = bool(post.is_completed)

    new_subtask = models.GroupSubtask(
        group_task_id=task_id,
        title=post.title,
        description=post.description,
        completed=completed_val,
        due_date=post.due_date,
    )
    db.add(new_subtask)
    _commit_or_rollback(db)
    db.refresh(new_subtask)
    return _to_group_subtask_response(new_subtask)


def _get_authorized_group_subtask(
    db: Session,
    group_id: int,
    subtask_id: int,
    user_id: int,
    *,
    task_id: Optional[int] = None,
) -> models.GroupSubtask:
    group, _ = _require_group_and_member(db, group_id, user_id)

    query = (
        db.query(models.GroupSubtask)
        .join(models.GroupTask)
        .filter(
            models.GroupSubtask.id == subtask_id,
            models.GroupTask.group_id == group_id,
        )
    )
    if task_id is not None:
        query = query.filter(models.GroupSubtask.group_task_id == task_id)

    subtask = query.first()
    if not subtask:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Subtask not found in this group")

    task = (
        db.query(models.GroupTask)
        .options(selectinload(models.GroupTask.assignee_links))
        .filter(models.GroupTask.id == subtask.group_task_id)
        .first()
    )
    if group.owners_id != user_id and (not task or not _is_user_assigned_to_task(task, user_id)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You are not authorized to modify subtasks for this task",
        )
    return subtask


def _apply_group_subtask_update(
    db: Session,
    subtask: models.GroupSubtask,
    update: schemas.GroupSubtaskUpdate,
) -> schemas.GroupSubtaskResponse:
    fields = update.model_fields_set
    if "title" in fields and update.title is not None:
        subtask.title = update.title
    if "description" in fields:
        subtask.description = update.description
    if "completed" in fields and update.completed is not None:
        subtask.completed = bool(update.completed)
    elif "is_completed" in fields and update.is_completed is not None:
        subtask.completed = bool(update.is_completed)
    if "due_date" in fields:
        subtask.due_date = update.due_date

    _commit_or_rollback(db)
    db.refresh(subtask)
    return _to_group_subtask_response(subtask)


@router.patch("/{group_id}/tasks/subtasks/{subtask_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupSubtaskResponse)
@router.put("/{group_id}/tasks/subtasks/{subtask_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupSubtaskResponse)
def update_group_subtask(
    group_id: int,
    subtask_id: int,
    update: schemas.GroupSubtaskUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    subtask = _get_authorized_group_subtask(db, group_id, subtask_id, current_user["id"])
    return _apply_group_subtask_update(db, subtask, update)


@router.patch("/{group_id}/tasks/{task_id}/subtasks/{subtask_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupSubtaskResponse)
@router.put("/{group_id}/tasks/{task_id}/subtasks/{subtask_id}", status_code=status.HTTP_200_OK, response_model=schemas.GroupSubtaskResponse)
def update_group_task_subtask(
    group_id: int,
    task_id: int,
    subtask_id: int,
    update: schemas.GroupSubtaskUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    subtask = _get_authorized_group_subtask(db, group_id, subtask_id, current_user["id"], task_id=task_id)
    return _apply_group_subtask_update(db, subtask, update)


@router.delete("/{group_id}/tasks/subtasks/{subtask_id}", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def delete_group_subtask(
    group_id: int,
    subtask_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    subtask = _get_authorized_group_subtask(db, group_id, subtask_id, current_user["id"])
    db.delete(subtask)
    _commit_or_rollback(db)
    return {"message": "Subtask deleted successfully"}


@router.delete("/{group_id}/tasks/{task_id}/subtasks/{subtask_id}", status_code=status.HTTP_200_OK, response_model=schemas.MessageResponse)
def delete_group_task_subtask(
    group_id: int,
    task_id: int,
    subtask_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    subtask = _get_authorized_group_subtask(db, group_id, subtask_id, current_user["id"], task_id=task_id)
    db.delete(subtask)
    _commit_or_rollback(db)
    return {"message": "Subtask deleted successfully"}
