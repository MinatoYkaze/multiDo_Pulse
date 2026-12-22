"""
SQLAlchemy ORM models defining the MultiDO database schema.

Core entities:
- `Users` — Registered accounts authenticated via Google OAuth.
- `tasks` & `Subtask` — Personal tasks and nested checklist items.
- `Groups`, `GroupMembers`, `GroupInvitations` — Shared workspaces, membership
  roles (`member` / `admin` / `owner`), and pending/accepted/rejected/expired invites.
- `GroupTasks`, `GroupTaskAssignees`, `GroupSubtasks` — Collaborative tasks,
  per-assignee completion state, and group subtasks.
- `OAuthExchangeCode` — Short-lived single-use codes for mobile OAuth handoff.
"""

import enum
from sqlalchemy import (
    BigInteger,
    Boolean,
    Column,
    DateTime,
    Enum,
    ForeignKey,
    Integer,
    String,
    UniqueConstraint,
    false,
)
from sqlalchemy.orm import relationship
from sqlalchemy.sql import func
from .database import Base

# Keep BIGINT on PostgreSQL while allowing INTEGER AUTOINCREMENT in SQLite.
_PK_TYPE = BigInteger().with_variant(Integer, "sqlite")


class InvitationStatus(str, enum.Enum):
    pending = "pending"
    accepted = "accepted"
    rejected = "rejected"
    expired = "expired"


class Role(str, enum.Enum):
    member = "member"
    admin = "admin"
    owner = "owner"


class Priority(str, enum.Enum):
    low = "low"
    medium = "medium"
    high = "high"
    urgent = "urgent"


class tasks(Base):
    __tablename__ = "Tasks"
    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    title = Column(String, nullable=False)
    content = Column(String, nullable=True, default="")
    completed = Column(Boolean, nullable=False, server_default=false(), default=False)
    priority = Column(String, nullable=True, default="medium")
    due_date = Column(DateTime(timezone=True), nullable=True)
    estimated_duration = Column(Integer, nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())
    users_id = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)

    @property
    def is_completed(self):
        return bool(self.completed)

    @is_completed.setter
    def is_completed(self, val):
        self.completed = bool(val)

    subtasks = relationship(
        "Subtask",
        back_populates="task",
        cascade="all, delete-orphan",
        passive_deletes=True,
        lazy="selectin",
    )


class Subtask(Base):
    __tablename__ = "subtasks"
    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    task_id = Column(BigInteger, ForeignKey("Tasks.id", ondelete="CASCADE"), nullable=False, index=True)
    title = Column(String, nullable=False)
    content = Column(String, nullable=True, default="")
    completed = Column(Boolean, nullable=False, server_default=false(), default=False)
    due_date = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())

    task = relationship("tasks", back_populates="subtasks")


class Users(Base):
    __tablename__ = "users"
    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    username = Column(String, nullable=False)
    email = Column(String, nullable=False, unique=True, index=True)
    google_id = Column(String, nullable=False, unique=True, index=True)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())


class Groups(Base):
    __tablename__ = "Group"
    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    name = Column(String, nullable=False)
    description = Column(String, nullable=False, default="")
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())
    owners_id = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)

    @property
    def owner_id(self):
        return self.owners_id

    members = relationship(
        "Members",
        back_populates="group",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )
    invitations = relationship(
        "GroupInvitation",
        back_populates="group",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )
    tasks = relationship(
        "GroupTask",
        back_populates="group",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )


class Members(Base):
    __tablename__ = "GroupMembers"
    __table_args__ = (
        UniqueConstraint("group_id", "user_id", name="uq_group_member"),
    )
    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    group_id = Column(BigInteger, ForeignKey("Group.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    role = Column(Enum(Role), nullable=False, default=Role.member)
    joined_at = Column(DateTime(timezone=True), server_default=func.now())

    group = relationship("Groups", back_populates="members")
    user = relationship("Users")


class GroupInvitation(Base):
    __tablename__ = "group_invitations"

    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    group_id = Column(BigInteger, ForeignKey("Group.id", ondelete="CASCADE"), nullable=False, index=True)
    email = Column(String(255), nullable=False, index=True)
    invited_user_id = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=True, index=True)
    invited_by = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    token = Column(String(255), unique=True, nullable=False)
    role = Column(Enum(Role), nullable=False, default=Role.member)
    status = Column(Enum(InvitationStatus), nullable=False, default=InvitationStatus.pending)
    responded_at = Column(DateTime(timezone=True), nullable=True)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())

    group = relationship("Groups", back_populates="invitations")
    inviter = relationship("Users", foreign_keys=[invited_by], backref="sent_invitations")
    invited_user = relationship("Users", foreign_keys=[invited_user_id])


class GroupTask(Base):
    __tablename__ = "group_tasks"

    id = Column(_PK_TYPE, primary_key=True, index=True, autoincrement=True)
    title = Column(String, nullable=False)
    description = Column(String, nullable=True)
    completed = Column(Boolean, nullable=False, server_default=false(), default=False)
    group_id = Column(BigInteger, ForeignKey("Group.id", ondelete="CASCADE"), nullable=False, index=True)
    assigned_to = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=True, index=True)
    created_by = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    priority = Column(String, nullable=True, default="medium")
    due_date = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())

    @property
    def is_completed(self):
        return bool(self.completed)

    @is_completed.setter
    def is_completed(self, val):
        self.completed = bool(val)

    group = relationship("Groups", back_populates="tasks")
    subtasks = relationship(
        "GroupSubtask",
        back_populates="task",
        cascade="all, delete-orphan",
        passive_deletes=True,
        lazy="selectin",
    )
    assignee_links = relationship(
        "GroupTaskAssignee",
        back_populates="task",
        cascade="all, delete-orphan",
        passive_deletes=True,
        lazy="selectin",
    )


class GroupTaskAssignee(Base):
    __tablename__ = "group_task_assignees"
    __table_args__ = (
        UniqueConstraint("group_task_id", "user_id", name="uq_group_task_assignee"),
    )

    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    group_task_id = Column(BigInteger, ForeignKey("group_tasks.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    completed = Column(Boolean, nullable=False, server_default=false(), default=False)
    assigned_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())

    task = relationship("GroupTask", back_populates="assignee_links")
    user = relationship("Users", lazy="selectin")


class GroupSubtask(Base):
    __tablename__ = "group_subtasks"

    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    group_task_id = Column(BigInteger, ForeignKey("group_tasks.id", ondelete="CASCADE"), nullable=False, index=True)
    title = Column(String, nullable=False)
    description = Column(String, nullable=True)
    completed = Column(Boolean, nullable=False, server_default=false(), default=False)
    due_date = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())

    @property
    def is_completed(self):
        return bool(self.completed)

    @is_completed.setter
    def is_completed(self, val):
        self.completed = bool(val)

    @property
    def task_id(self):
        return self.group_task_id

    task = relationship("GroupTask", back_populates="subtasks")


class OAuthExchangeCode(Base):
    __tablename__ = "oauth_exchange_codes"

    id = Column(_PK_TYPE, primary_key=True, nullable=False, autoincrement=True)
    code_hash = Column(String(128), unique=True, nullable=False, index=True)
    user_id = Column(BigInteger, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    used = Column(Boolean, nullable=False, server_default=false(), default=False)
    created_at = Column(DateTime(timezone=True), nullable=False, server_default=func.now())

    user = relationship("Users")
