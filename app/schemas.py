"""
Pydantic v2 request/response schemas for all MultiDO API endpoints.

Provides:
- Non-blank string validation helpers (`_require_non_blank`, `_optional_non_blank`).
- Personal task & subtask payloads (`Tasks`, `TaskUpdate`, `TasksPost`, `Subtask*`).
- Group, member, invitation, and group-task payloads.
- User profile and auth token responses.

Note: `completed` and `is_completed` are both accepted/returned for backward
compatibility with older Flutter and API clients.
"""

from datetime import datetime
from typing import List, Optional
from pydantic import BaseModel, ConfigDict, EmailStr, Field, field_validator
from app.models import InvitationStatus, Priority, Role


def _require_non_blank(value: str, field_name: str) -> str:
    cleaned = value.strip()
    if not cleaned:
        raise ValueError(f"{field_name} cannot be empty")
    return cleaned


def _optional_non_blank(value: Optional[str], field_name: str) -> Optional[str]:
    if value is None:
        return None
    return _require_non_blank(value, field_name)


class Tasks(BaseModel):
    title: str
    content: Optional[str] = ""
    description: Optional[str] = None
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    priority: Optional[Priority] = Priority.medium
    due_date: Optional[datetime] = None
    estimated_duration: Optional[int] = Field(default=None, ge=1)

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: str) -> str:
        return _require_non_blank(v, "title")


class TaskUpdate(BaseModel):
    title: Optional[str] = None
    content: Optional[str] = None
    description: Optional[str] = None
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    priority: Optional[Priority] = None
    due_date: Optional[datetime] = None
    estimated_duration: Optional[int] = Field(default=None, ge=1)

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: Optional[str]) -> Optional[str]:
        return _optional_non_blank(v, "title")


class TasksCreate(Tasks):
    pass


class SubtaskCreate(BaseModel):
    title: str
    content: Optional[str] = ""
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    due_date: Optional[datetime] = None

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: str) -> str:
        return _require_non_blank(v, "title")


class SubtaskUpdate(BaseModel):
    title: Optional[str] = None
    content: Optional[str] = None
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    due_date: Optional[datetime] = None

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: Optional[str]) -> Optional[str]:
        return _optional_non_blank(v, "title")


class SubtaskResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    task_id: int
    title: str
    content: Optional[str] = ""
    completed: bool = False
    is_completed: bool = False
    due_date: Optional[datetime] = None


class TasksPost(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    title: str
    content: Optional[str] = ""
    description: Optional[str] = ""
    completed: bool = False
    is_completed: bool = False
    priority: Optional[str] = "medium"
    due_date: Optional[datetime] = None
    estimated_duration: Optional[int] = None
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None
    subtasks: List[SubtaskResponse] = []


class UserCreate(BaseModel):
    username: str
    email: EmailStr
    password: str = Field(min_length=8, max_length=72)


class UserPost(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    email: str
    name: Optional[str] = None
    username: Optional[str] = None


class Token(BaseModel):
    access_token: str
    token_type: str
    refresh_token: Optional[str] = None


class GoogleTokenVerify(BaseModel):
    id_token: Optional[str] = None
    access_token: Optional[str] = None
    server_auth_code: Optional[str] = None


class NativeExchangeRequest(BaseModel):
    code: str

    @field_validator("code")
    @classmethod
    def validate_code(cls, v: str) -> str:
        return _require_non_blank(v, "code")


class TokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    refresh_token: Optional[str] = None
    user: Optional[UserPost] = None


class Group(BaseModel):
    name: str
    description: Optional[str] = ""

    @field_validator("name")
    @classmethod
    def validate_name(cls, v: str) -> str:
        return _require_non_blank(v, "name")


class GroupPost(Group):
    model_config = ConfigDict(from_attributes=True)

    id: int
    created_at: Optional[datetime] = None
    owner_id: Optional[int] = None
    owners_id: Optional[int] = None
    member_count: Optional[int] = 0
    task_count: Optional[int] = 0
    completed_task_count: Optional[int] = 0


class UpdateGroup(BaseModel):
    name: Optional[str] = None
    description: Optional[str] = None

    @field_validator("name")
    @classmethod
    def validate_name(cls, v: Optional[str]) -> Optional[str]:
        return _optional_non_blank(v, "name")


class GroupInvitationBase(BaseModel):
    email: EmailStr
    role: Optional[Role] = Role.member


class GroupInvitationCreate(GroupInvitationBase):
    expires_at: datetime


class GroupInvitationRespond(BaseModel):
    status: InvitationStatus


class InGroupInvitationResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    group_id: int
    invited_user_id: Optional[int] = None
    invited_by: int
    email: Optional[str] = None
    token: Optional[str] = None
    role: Optional[Role] = Role.member
    status: InvitationStatus
    created_at: datetime
    responded_at: Optional[datetime] = None
    expires_at: datetime
    group_name: Optional[str] = None
    inviter_name: Optional[str] = None
    inviter_email: Optional[str] = None


GroupInvitationResponse = InGroupInvitationResponse


class GroupMemberResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    user_id: Optional[int] = None
    group_id: Optional[int] = None
    username: str
    email: str
    role: Role
    joined_at: Optional[datetime] = None


class MessageResponse(BaseModel):
    message: str


class GroupTasksCreate(BaseModel):
    title: str
    description: Optional[str] = None
    assigned_to: Optional[int] = None
    assignee_ids: Optional[List[int]] = None
    priority: Optional[Priority] = Priority.medium
    due_date: Optional[datetime] = None

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: str) -> str:
        return _require_non_blank(v, "title")


class GroupTaskUpdate(BaseModel):
    title: Optional[str] = None
    description: Optional[str] = None
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    priority: Optional[Priority] = None
    due_date: Optional[datetime] = None
    assigned_to: Optional[int] = None
    assignee_ids: Optional[List[int]] = None

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: Optional[str]) -> Optional[str]:
        return _optional_non_blank(v, "title")


class GroupTaskAssignmentUpdate(BaseModel):
    completed: bool


class GroupAssigneeResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    user_id: int
    username: str
    completed: bool = False
    assigned_at: Optional[datetime] = None


class GroupSubtaskCreate(BaseModel):
    title: str
    description: Optional[str] = None
    group_task_id: Optional[int] = None
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    due_date: Optional[datetime] = None

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: str) -> str:
        return _require_non_blank(v, "title")


class GroupSubtaskUpdate(BaseModel):
    title: Optional[str] = None
    description: Optional[str] = None
    completed: Optional[bool] = None
    is_completed: Optional[bool] = None
    due_date: Optional[datetime] = None

    @field_validator("title")
    @classmethod
    def validate_title(cls, v: Optional[str]) -> Optional[str]:
        return _optional_non_blank(v, "title")


class GroupSubtaskResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    task_id: int
    group_task_id: Optional[int] = None
    title: str
    description: Optional[str] = None
    completed: bool = False
    is_completed: bool = False
    due_date: Optional[datetime] = None
    created_at: Optional[datetime] = None


class GroupTaskResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    title: str
    description: Optional[str] = None
    completed: bool = False
    is_completed: bool = False
    priority: Optional[str] = "medium"
    due_date: Optional[datetime] = None
    group_id: int
    assigned_to: Optional[int] = None
    assignee_name: Optional[str] = None
    assignees: List[GroupAssigneeResponse] = []
    created_by: int
    created_at: datetime
    updated_at: Optional[datetime] = None
    subtasks: List[GroupSubtaskResponse] = []
