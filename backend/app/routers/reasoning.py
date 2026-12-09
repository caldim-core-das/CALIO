import logging
from typing import Dict, Any, List, Optional, Union
from fastapi import APIRouter, HTTPException, Request, status, Depends
from pydantic import BaseModel, Field

from ..config import settings
from ..auth import get_current_user, AuthenticatedUser, tenant_memory_store, reason_rate_limiter
from ..services.groq_service import groq_service
from ..services.web_search_service import web_search_service

logger = logging.getLogger("siribot.reasoning")

router = APIRouter(prefix="/api/v1/reason", tags=["LLM Reasoning & Orchestration"])


class MessageTurn(BaseModel):
    role: str = Field(..., description="Role: 'user', 'assistant', or 'system'")
    content: str = Field(..., description="Turn text content")


class ToolResultItem(BaseModel):
    tool_call_id: str = Field(..., description="The ID of the tool call being answered.")
    name: str = Field(..., description="The name of the tool executed.")
    arguments: Optional[Dict[str, Any]] = Field(default=None, description="The arguments that were passed to the tool call.")
    result: Dict[str, Any] = Field(..., description="Structured result data from execution.")


class ReasoningRequest(BaseModel):
    prompt: str = Field(..., max_length=8000, description="The user's query or voice utterance to reason about.")
    conversation_history: Optional[List[MessageTurn]] = Field(
        default=None,
        max_length=40,
        description="Prior conversational turns for multi-turn context.",
    )
    persistent_memory: Optional[Union[List[str], str]] = Field(
        default=None,
        description="Persistent user-approved memory (e.g. preferences, saved facts).",
    )
    task_context: Optional[str] = Field(
        default=None,
        description="Turn-scoped active task context (e.g. current email composition slots).",
    )
    current_device_time: Optional[str] = Field(
        default=None,
        description="ISO timestamp or formatted time from the user device.",
    )
    session_id: Optional[str] = Field(
        default=None,
        description="Optional session tracking identifier.",
    )
    model: Optional[str] = Field(
        default=None,
        description="Optional model override.",
    )
    tools: Optional[List[Dict[str, Any]]] = Field(
        default=None,
        description="Optional tools specification override.",
    )
    tool_results: Optional[List[ToolResultItem]] = Field(
        default=None,
        description="Results from previously executed tools to feed back to the LLM.",
    )
    auto_execute_search: bool = Field(
        default=True,
        description="Whether the backend should automatically execute web_search and synthesize final answer.",
    )
    image_base64: Optional[str] = Field(
        default=None,
        description="Base64-encoded image data for multimodal vision queries.",
    )


class ToolCallOutput(BaseModel):
    id: str
    name: str
    arguments: Dict[str, Any]


class ReasoningResponse(BaseModel):
    answer: str = Field(default="", description="The AI reasoning response or speech synthesis.")
    content: Optional[str] = Field(default=None, description="Raw model text content.")
    tool_calls: Optional[List[ToolCallOutput]] = Field(
        default=None,
        description="List of device/client tool calls selected by the LLM for execution.",
    )
    search_data: Optional[Dict[str, Any]] = Field(
        default=None,
        description="Retrieved live search facts if web search was executed.",
    )
    model: str = Field(..., description="The Groq model used to generate the response.")
    prompt: str = Field(..., description="The original prompt processed.")
    status: str = Field(default="success", description="Status of the reasoning operation.")


class SearchRequest(BaseModel):
    query: str = Field(..., max_length=500, description="Search query string.")
    search_type: Optional[str] = Field(default=None, max_length=32, description="Optional search category hint (weather, news, factual).")


class SearchResponse(BaseModel):
    query: str
    status: str
    success: bool = True
    source: str
    results: List[Dict[str, Any]]
    timestamp: str
    answer: Optional[str] = None
    message: Optional[str] = None
    sources: List[Dict[str, str]] = Field(default_factory=list)
    grounding_provider: Optional[str] = None
    search_queries: List[str] = Field(default_factory=list)


class ReasoningStatusResponse(BaseModel):
    configured: bool = Field(..., description="Whether GROQ_API_KEY is configured.")
    model: str = Field(..., description="Configured Groq model.")
    provider: str = Field(default="Groq Cloud LLM", description="Provider name.")
    capabilities: List[str] = Field(
        default=[
            "dynamic_tool_orchestration",
            "openai_compatible_function_calling",
            "real_time_web_search",
            "persistent_memory_separation",
        ],
        description="Active backend intelligence capabilities.",
    )


@router.get("/status", response_model=ReasoningStatusResponse)
async def get_reasoning_status():
    """Returns the backend Groq LLM configuration and capability status."""
    return ReasoningStatusResponse(
        configured=settings.is_groq_configured(),
        model=settings.groq_model,
    )


@router.post("", response_model=ReasoningResponse, status_code=status.HTTP_200_OK)
@router.post("/orchestrate", response_model=ReasoningResponse, status_code=status.HTTP_200_OK)
async def reason_query(
    http_request: Request,
    request: ReasoningRequest,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Processes a user question, intent, or multi-step tool orchestration loop."""
    client_host = http_request.client.host if http_request.client else "unknown"
    reason_rate_limiter.check(f"{current_user.user_id}:{client_host}")

    if not request.prompt.strip() and not request.tool_results:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Prompt or tool results must be provided.",
        )

    if request.image_base64 and len(request.image_base64) > 4_000_000:
        raise HTTPException(
            status_code=status.HTTP_413_CONTENT_TOO_LARGE,
            detail="Image payload exceeds 4 MB limit.",
        )

    if settings.is_production:
        request.model = None
        request.tools = None

    history_dicts: Optional[List[Dict[str, str]]] = None
    if request.conversation_history:
        history_dicts = [
            {"role": turn.role, "content": turn.content}
            for turn in request.conversation_history
        ]

    tool_results_dicts: Optional[List[Dict[str, Any]]] = None
    if request.tool_results:
        tool_results_dicts = [
            {
                "tool_call_id": tr.tool_call_id,
                "name": tr.name,
                "arguments": tr.arguments or {},
                "result": tr.result,
            }
            for tr in request.tool_results
        ]

    # Merge client request memory with isolated server-side tenant memory.
    # Do NOT auto-persist request.persistent_memory into tenant_memory_store to prevent polluting storage with temporary context!
    tenant_memory = tenant_memory_store.get_memory(current_user.user_id)
    memory_list: List[str] = list(tenant_memory)
    if request.persistent_memory:
        if isinstance(request.persistent_memory, str):
            if request.persistent_memory not in memory_list:
                memory_list.append(request.persistent_memory)
        elif isinstance(request.persistent_memory, list):
            for item in request.persistent_memory:
                if item not in memory_list:
                    memory_list.append(item)

    result = await groq_service.reason(
        prompt=request.prompt,
        conversation_history=history_dicts,
        persistent_memory=memory_list if memory_list else None,
        task_context=request.task_context,
        current_device_time=request.current_device_time,
        model_override=request.model,
        tools=request.tools,
        tool_results=tool_results_dicts,
        auto_execute_search=request.auto_execute_search,
        image_base64=request.image_base64,
    )

    formatted_tool_calls: Optional[List[ToolCallOutput]] = None
    if result.get("tool_calls"):
        formatted_tool_calls = [
            ToolCallOutput(
                id=tc["id"],
                name=tc["name"],
                arguments=tc["arguments"],
            )
            for tc in result["tool_calls"]
        ]

    return ReasoningResponse(
        answer=result.get("answer", ""),
        content=result.get("content", result.get("answer")),
        tool_calls=formatted_tool_calls,
        search_data=result.get("search_data"),
        model=result["model"],
        prompt=result["prompt"],
        status=result.get("status", "success"),
    )


@router.post("/search", response_model=SearchResponse, status_code=status.HTTP_200_OK)
async def search_query(
    http_request: Request,
    request: SearchRequest,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Performs a direct real-time web search (weather, news, facts) without invoking LLM."""
    client_host = http_request.client.host if http_request.client else "unknown"
    reason_rate_limiter.check(f"{current_user.user_id}:{client_host}")

    if not request.query.strip():
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Query cannot be empty.",
        )

    search_result = await web_search_service.search(request.query, search_type=request.search_type)
    return SearchResponse(
        query=search_result.get("query", request.query),
        status=search_result.get("status", "success"),
        success=search_result.get("status") == "success",
        source=search_result.get("source", "Web Search Gateway"),
        results=search_result.get("results", []),
        timestamp=search_result.get("timestamp", ""),
        answer=search_result.get("answer"),
        message=search_result.get("message"),
        sources=search_result.get("sources", []),
        grounding_provider=search_result.get("grounding_provider"),
        search_queries=search_result.get("search_queries", []),
    )


@router.delete("/tenant/memory", status_code=status.HTTP_200_OK)
async def clear_tenant_memory(
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Clears all stored memory for this tenant."""
    client_host = request.client.host if request.client else "unknown"
    reason_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    tenant_memory_store.clear_memory(current_user.user_id)
    return {
        "status": "success",
        "user_id": current_user.user_id,
        "message": f"Tenant memory cleared for '{current_user.user_id}'.",
    }


@router.delete("/tenant", status_code=status.HTTP_200_OK)
async def delete_tenant_account(
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Cryptographic erasure: deletes all stored data and memory for this tenant."""
    client_host = request.client.host if request.client else "unknown"
    reason_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    tenant_memory_store.delete_account(current_user.user_id)
    return {
        "status": "success",
        "user_id": current_user.user_id,
        "message": f"Tenant account '{current_user.user_id}' and all memory permanently erased.",
    }


@router.get("/tenant/memory", status_code=status.HTTP_200_OK)
async def get_tenant_memory(
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Returns stored persistent memory items scoped to the authenticated tenant."""
    client_host = request.client.host if request.client else "unknown"
    reason_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    return {
        "user_id": current_user.user_id,
        "memory": tenant_memory_store.get_memory(current_user.user_id),
    }
