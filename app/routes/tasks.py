"""
Personal tasks and subtasks CRUD router (`/tasks`).

All endpoints require an authenticated user via `get_current_user` and strictly
scope queries/mutations to `tasks.users_id == current_user.id`.
Helper functions normalize priority values, reconcile `completed`/`is_completed`,
and serialize ORM instances into Pydantic `TasksPost`/`SubtaskResponse` payloads.
"""

from typing import List, Optional
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from .. import database, models, schemas
from ..auth import get_current_user

router = APIRouter(
    prefix="/tasks",
    tags=["Posts"],
)

_VALID_PRIORITIES = {"low", "medium", "high", "urgent"}


def _normalize_priority(raw: object) -> str:
    if raw is None:
        return "medium"
    val = getattr(raw, "value", raw)
    cleaned = str(val).strip().lower()
    return cleaned if cleaned in _VALID_PRIORITIES else "medium"


def _resolve_completed(
    fields: set[str],
    completed: Optional[bool],
    is_completed: Optional[bool],
    *,
    default: Optional[bool] = None,
) -> Optional[bool]:
    if "completed" in fields and completed is not None:
        return bool(completed)
    if "is_completed" in fields and is_completed is not None:
        return bool(is_completed)
    if completed is not None:
        return bool(completed)
    if is_completed is not None:
        return bool(is_completed)
    return default


def _commit_or_rollback(db: Session) -> None:
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise


def _to_subtask_response(s: models.Subtask) -> schemas.SubtaskResponse:
    done = bool(s.completed)
    return schemas.SubtaskResponse(
        id=s.id,
        task_id=s.task_id,
        title=s.title,
        content=s.content or "",
        completed=done,
        is_completed=done,
        due_date=s.due_date,
    )


def _to_task_post(t: models.tasks) -> schemas.TasksPost:
    done = bool(t.completed)
    sorted_subs = sorted(getattr(t, "subtasks", None) or [], key=lambda s: s.id)
    return schemas.TasksPost(
        id=t.id,
        title=t.title,
        content=t.content or "",
        description=t.content or "",
        completed=done,
        is_completed=done,
        priority=_normalize_priority(t.priority),
        due_date=t.due_date,
        estimated_duration=t.estimated_duration,
        created_at=t.created_at,
        updated_at=t.updated_at,
        subtasks=[_to_subtask_response(s) for s in sorted_subs],
    )


@router.get("/", status_code=status.HTTP_200_OK, response_model=List[schemas.TasksPost])
def get_tasks(
    current_user=Depends(get_current_user),
    db: Session = Depends(database.get_db),
):
    task_records = (
        db.query(models.tasks)
        .filter(models.tasks.users_id == current_user["id"])
        .order_by(models.tasks.id.desc())
        .all()
    )
    return [_to_task_post(t) for t in task_records]


@router.post("/", status_code=status.HTTP_200_OK, response_model=schemas.TasksPost)
def post_tasks(
    posts: schemas.Tasks,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    content_val = posts.description if posts.description is not None else (posts.content or "")
    completed_val = _resolve_completed(
        posts.model_fields_set,
        posts.completed,
        posts.is_completed,
        default=False,
    )
    added = models.tasks(
        title=posts.title,
        content=content_val,
        completed=bool(completed_val),
        priority=_normalize_priority(posts.priority),
        due_date=posts.due_date,
        estimated_duration=posts.estimated_duration,
        users_id=current_user["id"],
    )
    db.add(added)
    _commit_or_rollback(db)
    db.refresh(added)
    return _to_task_post(added)


@router.get("/{id}", status_code=status.HTTP_200_OK, response_model=schemas.TasksPost)
def getting_tasks(
    id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    ans = (
        db.query(models.tasks)
        .filter(models.tasks.id == id, models.tasks.users_id == current_user["id"])
        .first()
    )
    if not ans:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invalid id")
    return _to_task_post(ans)


@router.delete("/{id}", status_code=status.HTTP_200_OK)
def delete_tasks(
    id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    deli = (
        db.query(models.tasks)
        .filter(models.tasks.id == id, models.tasks.users_id == current_user["id"])
        .first()
    )
    if not deli:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invalid id or id does not exist")
    db.delete(deli)
    _commit_or_rollback(db)
    return {"message": "Deleted successfully"}


@router.put("/{id}", status_code=status.HTTP_200_OK, response_model=schemas.TasksPost)
def update_tasks(
    id: int,
    posts: schemas.TaskUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    qur = (
        db.query(models.tasks)
        .filter(models.tasks.id == id, models.tasks.users_id == current_user["id"])
        .first()
    )
    if not qur:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="id does not exist or not found")

    fields = posts.model_fields_set
    if "title" in fields and posts.title is not None:
        qur.title = posts.title
    if "content" in fields or "description" in fields:
        if "description" in fields:
            if posts.description is not None:
                qur.content = posts.description
            elif "content" in fields and posts.content is not None:
                qur.content = posts.content
            else:
                qur.content = ""
        elif posts.content is not None:
            qur.content = posts.content
        else:
            qur.content = ""

    completed_val = _resolve_completed(fields, posts.completed, posts.is_completed)
    if completed_val is not None:
        qur.completed = completed_val

    if "priority" in fields and posts.priority is not None:
        qur.priority = _normalize_priority(posts.priority)
    if "due_date" in fields:
        # Allow explicit `due_date: null` to clear the deadline.
        qur.due_date = posts.due_date
    if "estimated_duration" in fields:
        qur.estimated_duration = posts.estimated_duration

    _commit_or_rollback(db)
    db.refresh(qur)
    return _to_task_post(qur)


@router.patch("/{id}", status_code=status.HTTP_200_OK, response_model=schemas.TasksPost)
def patch_tasks(
    id: int,
    posts: schemas.TaskUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    return update_tasks(id=id, posts=posts, db=db, current_user=current_user)


# Subtask endpoints
@router.get("/{task_id}/subtasks", response_model=List[schemas.SubtaskResponse])
def get_subtasks(
    task_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    task = (
        db.query(models.tasks)
        .filter(models.tasks.id == task_id, models.tasks.users_id == current_user["id"])
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found")
    subtasks = (
        db.query(models.Subtask)
        .filter(models.Subtask.task_id == task_id)
        .order_by(models.Subtask.id.asc())
        .all()
    )
    return [_to_subtask_response(s) for s in subtasks]


@router.post(
    "/{task_id}/subtasks",
    status_code=status.HTTP_201_CREATED,
    response_model=schemas.SubtaskResponse,
)
def create_subtask(
    task_id: int,
    post: schemas.SubtaskCreate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    task = (
        db.query(models.tasks)
        .filter(models.tasks.id == task_id, models.tasks.users_id == current_user["id"])
        .first()
    )
    if not task:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found")
    completed_val = _resolve_completed(
        post.model_fields_set,
        post.completed,
        post.is_completed,
        default=False,
    )
    subtask = models.Subtask(
        task_id=task_id,
        title=post.title,
        content=post.content or "",
        completed=bool(completed_val),
        due_date=post.due_date,
    )
    db.add(subtask)
    _commit_or_rollback(db)
    db.refresh(subtask)
    return _to_subtask_response(subtask)


@router.put("/subtasks/{subtask_id}", response_model=schemas.SubtaskResponse)
@router.patch("/subtasks/{subtask_id}", response_model=schemas.SubtaskResponse)
def update_subtask(
    subtask_id: int,
    post: schemas.SubtaskUpdate,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    subtask = (
        db.query(models.Subtask)
        .join(models.tasks)
        .filter(
            models.Subtask.id == subtask_id,
            models.tasks.users_id == current_user["id"],
        )
        .first()
    )
    if not subtask:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Subtask not found")

    fields = post.model_fields_set
    if "title" in fields and post.title is not None:
        subtask.title = post.title
    if "content" in fields:
        subtask.content = post.content or ""
    completed_val = _resolve_completed(fields, post.completed, post.is_completed)
    if completed_val is not None:
        subtask.completed = completed_val
    if "due_date" in fields:
        subtask.due_date = post.due_date

    _commit_or_rollback(db)
    db.refresh(subtask)
    return _to_subtask_response(subtask)


@router.delete("/subtasks/{subtask_id}", status_code=status.HTTP_200_OK)
def delete_subtask(
    subtask_id: int,
    db: Session = Depends(database.get_db),
    current_user=Depends(get_current_user),
):
    subtask = (
        db.query(models.Subtask)
        .join(models.tasks)
        .filter(
            models.Subtask.id == subtask_id,
            models.tasks.users_id == current_user["id"],
        )
        .first()
    )
    if not subtask:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Subtask not found")
    db.delete(subtask)
    _commit_or_rollback(db)
    return {"message": "Subtask deleted successfully"}
