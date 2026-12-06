from __future__ import annotations

from datetime import datetime
from typing import Any
import uuid

from sqlalchemy import (
    Boolean,
    DateTime,
    Float,
    ForeignKey,
    Index,
    Integer,
    JSON,
    String,
    Text,
)
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship
from sqlalchemy.sql import func

class Base(DeclarativeBase):
    pass


class User(Base):
    __tablename__ = "users"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    username: Mapped[str | None] = mapped_column(String, unique=True, index=True, nullable=True)
    email: Mapped[str | None] = mapped_column(String, unique=True, index=True, nullable=True)
    hashed_password: Mapped[str | None] = mapped_column(String, nullable=True)
    role: Mapped[str | None] = mapped_column(String, default="owner")  # 'owner' | 'user'
    preferred_model: Mapped[str | None] = mapped_column(String, default="standard", nullable=True)  # 'standard' | 'bro'
    created_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())

    # Stable, opaque ID used by the browser to namespace the on-device IndexedDB vault.
    public_id: Mapped[str | None] = mapped_column(
        String,
        unique=True,
        index=True,
        nullable=True,
        default=lambda: uuid.uuid4().hex,
    )

    conversations: Mapped[list[Conversation]] = relationship("Conversation", back_populates="user")


class PairedDevice(Base):
    """Companion devices (Flutter iOS/Android app, remote browser) paired to this local Eno host."""
    __tablename__ = "paired_devices"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    device_id: Mapped[str | None] = mapped_column(String, unique=True, index=True, default=lambda: uuid.uuid4().hex)
    user_id: Mapped[int] = mapped_column(Integer, ForeignKey("users.id"), index=True, nullable=False, default=1)
    name: Mapped[str] = mapped_column(String, nullable=False, default="Companion Device")
    platform: Mapped[str] = mapped_column(String, nullable=False, default="mobile")  # 'ios' | 'android' | 'web' | 'mobile'
    token_hash: Mapped[str] = mapped_column(String, index=True, nullable=False)
    revoked: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    created_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())
    last_seen: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())


class LifeState(Base):
    """Persistent inner-life vitals and autonomous state for Eno as a living entity."""
    __tablename__ = "life_state"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    mood: Mapped[str] = mapped_column(String, default="chill", nullable=False)
    energy: Mapped[float] = mapped_column(Float, default=0.85, nullable=False)
    curiosity: Mapped[float] = mapped_column(Float, default=0.35, nullable=False)
    social: Mapped[float] = mapped_column(Float, default=0.75, nullable=False)
    boredom: Mapped[float] = mapped_column(Float, default=0.15, nullable=False)
    activity: Mapped[str] = mapped_column(String, default="observing", nullable=False)
    current_thought: Mapped[str] = mapped_column(String, default="Settling in on the desk...", nullable=False)
    do_not_disturb: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    last_interaction_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())
    last_spontaneous_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    total_interactions: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    updated_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class Document(Base):
    __tablename__ = "documents"
    id: Mapped[str] = mapped_column(String, primary_key=True, index=True)  # UUID
    title: Mapped[str | None] = mapped_column(String, index=True)
    course: Mapped[str | None] = mapped_column(String, index=True)
    type: Mapped[str | None] = mapped_column(String)  # pdf, slide, etc
    created: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())
    updated: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), onupdate=func.now())
    hash: Mapped[str | None] = mapped_column(String, index=True)
    pages: Mapped[int | None] = mapped_column(Integer)
    author: Mapped[str | None] = mapped_column(String)
    source: Mapped[str | None] = mapped_column(String)
    status: Mapped[str | None] = mapped_column(String)  # processing, ready, failed
    filepath: Mapped[str | None] = mapped_column(String)


class Video(Base):
    __tablename__ = "videos"
    id: Mapped[str] = mapped_column(String, primary_key=True, index=True)  # UUID or YouTube ID
    title: Mapped[str | None] = mapped_column(String, index=True)
    channel: Mapped[str | None] = mapped_column(String)
    duration: Mapped[int | None] = mapped_column(Integer)
    transcript_path: Mapped[str | None] = mapped_column(String)
    summary: Mapped[str | None] = mapped_column(Text)
    status: Mapped[str | None] = mapped_column(String)


class Conversation(Base):
    __tablename__ = "conversations"
    id: Mapped[str] = mapped_column(String, primary_key=True, index=True)  # UUID
    user_id: Mapped[int | None] = mapped_column(Integer, ForeignKey("users.id"), nullable=True)
    title: Mapped[str | None] = mapped_column(String)
    created: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())
    updated: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), onupdate=func.now())
    course: Mapped[str | None] = mapped_column(String)
    mode: Mapped[str | None] = mapped_column(String)
    summary: Mapped[str | None] = mapped_column(Text)

    user: Mapped[User | None] = relationship("User", back_populates="conversations")
    messages: Mapped[list[Message]] = relationship("Message", back_populates="conversation")


class Message(Base):
    __tablename__ = "messages"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    conversation_id: Mapped[str | None] = mapped_column(String, ForeignKey("conversations.id"))
    role: Mapped[str | None] = mapped_column(String)  # user, assistant
    content: Mapped[str | None] = mapped_column(Text)
    timestamp: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())
    references: Mapped[Any] = mapped_column(JSON, nullable=True)

    conversation: Mapped[Conversation | None] = relationship("Conversation", back_populates="messages")


class Memory(Base):
    __tablename__ = "memories"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    user_id: Mapped[int | None] = mapped_column(Integer, ForeignKey("users.id"))
    type: Mapped[str | None] = mapped_column(String)  # working, session, long-term, persona, episodic
    fact: Mapped[str | None] = mapped_column(Text)
    confidence: Mapped[float | None] = mapped_column(Float, default=0.9)
    timestamp: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now())


class StudyProgress(Base):
    __tablename__ = "study_progress"
    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    user_id: Mapped[int | None] = mapped_column(Integer, ForeignKey("users.id"))
    subject: Mapped[str | None] = mapped_column(String, index=True)
    mastery_percentage: Mapped[float | None] = mapped_column(Float)
    weak_topics: Mapped[Any] = mapped_column(JSON, nullable=True)


class ChatAttachment(Base):
    """
    Chat attachments with local-first extraction and private Qdrant RAG indexing.
    Scoped to chat_id + user_id.
    """
    __tablename__ = "chat_attachments"
    id: Mapped[str] = mapped_column(String, primary_key=True, index=True)  # UUID
    chat_id: Mapped[str] = mapped_column(String, index=True, nullable=False)
    user_id: Mapped[int] = mapped_column(Integer, ForeignKey("users.id"), index=True, nullable=False)
    workspace: Mapped[str] = mapped_column(String, default="personal", nullable=False)
    filename: Mapped[str] = mapped_column(String, nullable=False)
    file_type: Mapped[str] = mapped_column(String, nullable=False)  # 'pdf', 'docx', 'pptx', 'xlsx', 'csv', 'image', 'text', 'code'
    mime_type: Mapped[str | None] = mapped_column(String, nullable=True)
    file_size: Mapped[int] = mapped_column(Integer, nullable=False)
    storage_path: Mapped[str] = mapped_column(String, nullable=False)
    status: Mapped[str] = mapped_column(String, default="ready", nullable=False)  # 'processing', 'ready', 'failed'
    extracted_text: Mapped[str | None] = mapped_column(Text, nullable=True)
    page_count: Mapped[int | None] = mapped_column(Integer, default=1)
    is_direct_context: Mapped[bool | None] = mapped_column(Boolean, default=False)
    qdrant_indexed: Mapped[bool | None] = mapped_column(Boolean, default=False)
    error_message: Mapped[str | None] = mapped_column(String, nullable=True)
    saved_to_kb: Mapped[bool | None] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), server_default=func.now(), index=True)

    __table_args__ = (
        Index("ix_chat_attachments_chat_user", "chat_id", "user_id"),
    )
