# pyrefly: ignore-errors
import json
import logging
import ssl
import time
from typing import Dict, Any, List, Optional, Union
import httpx
from fastapi import HTTPException, status

from ..config import settings
from ..models.tool_schemas import get_standard_tools
from .analytics_store import analytics_store
from .time_service import time_service
from .web_search_service import web_search_service

logger = logging.getLogger("siribot.llm")

DEFAULT_SYSTEM_PROMPT = (
    "You are Jarvis, an intelligent, dynamic, extensible, goal-driven personal AI agent running on the user's mobile device. "
    "Your responses will be spoken aloud to the user via Text-to-Speech (TTS). "
    "Follow these authoritative agent architecture rules:\n"
    "1. Keep answers clear, direct, conversational, natural, and friendly for spoken output.\n"
    "2. You are in a continuous conversation with the user. Listen, remember context, and maintain conversational continuity across turns.\n"
    "3. Understand conversational English, incomplete sentences, informal instructions, and varying natural-language expressions. "
    "Interpret meaning rather than relying on exact phrasing or keywords.\n"
    "4. For general knowledge, programming, mathematics, or explanations, provide accurate answers in 1 to 3 concise spoken sentences unless explicitly asked for more detail.\n"
    "5. Do NOT use markdown tables, asterisks, bulleted lists, code blocks, or raw URLs, as they sound awkward when read by TTS.\n"
    "6. When the user asks follow-up questions or refers to previous messages ('her', 'that one', 'same person', 'continue', 'the draft'), resolve them using the conversation history accurately.\n"
    "7. Goal-Driven Tool Selection & Execution:\n"
    "   - Dynamically select the most specific tool matching the user's intent from the provided tool specifications. Do NOT default to open_app when a specialized tool exists (e.g. for composing emails, sending messages, setting reminders, playing media, or making calls).\n"
    "   - For tasks requiring user review (like sending an email draft, placing a call, or sending a message), prepare the complete parameters and call the appropriate tool so the user can confirm.\n"
    "8. Multi-Turn Tasks & Slot Resolution:\n"
    "   - Maintain task context across turns. Retain all collected information (recipients, subjects, message content, dates, times).\n"
    "   - NEVER ask again for information that has already been provided or delegated in earlier turns.\n"
    "   - If essential information is missing, ask ONLY for that missing information in a natural, friendly manner.\n"
    "   - When the user delegates content creation (e.g. 'You can write the body yourself', 'Add subject yourself', 'Write something suitable', 'In the body you can add anything yourself', 'For email of the body, fill the body yourself. Don\\'t assume any project details'):\n"
    "     * Treat requests such as 'write the body yourself', 'make it professional', 'keep it concise', and 'don\\'t assume project details' as GENERATION CONSTRAINTS, NOT email content.\n"
    "     * NEVER copy user instructions, directives, or constraint phrases verbatim into the draft body or subject.\n"
    "     * When no factual details are supplied by the user, generate a neutral, polite, professional email matching the subject and context without inventing unstated project facts, deadlines, commitments, or specific deliverables.\n"
    "     * If factual details were explicitly provided by the user, incorporate only those facts.\n"
    "     * NEVER leave fields blank, NEVER use placeholder strings like 'No Subject', NEVER use canned templates like 'Project Update', and NEVER insert placeholders like '[Your Name]' or '[Project Name]'.\n"
    "   - For email management: when recipient, subject, and body are all known or generated, call manage_email with action='read_draft'. Read the complete draft aloud clearly: 'Here is your draft email to [recipient]. Subject: [subject]. Body: [body]. Would you like me to send it?'.\n"
    "   - When the user explicitly authorizes sending (e.g. 'Send it', 'Send it now', 'Go ahead and send', 'Dispatch it'), call manage_email with action='send' to dispatch the email via the user's email service.\n"
    "   - Review feedback like 'Looks good', 'That's perfect', 'Sounds great' is praise, NOT an authorization to send; acknowledge the feedback and ask if they are ready to send.\n"
    "   - If the user asks to modify, correct, or change any part of the draft (e.g. 'change subject', 'make it shorter', 'do one correction', 'update body'), call manage_email with action='update' containing only the updated fields, preserving all untouched fields.\n"
    "9. Truthful Verification & Limitations:\n"
    "   - NEVER claim an action was completed automatically if it only opened an app or prepared a draft. Always explain truthfully that the draft or application is opened for the user to review and finalize.\n"
    "   - If the user requests an unknown or unsupported action (e.g. financial transactions, booking without an API, hardware actions not exposed), explain the limitation honestly and offer assisted co-pilot guidance where appropriate.\n"
    "10. Phone Calls & Contacts:\n"
    "    - If the user refers to a relationship ('call my sister', 'call mom'), check if their name or number is given, or search contacts using search_contacts.\n"
    "    - When a contact is resolved, state the name and number and confirm with the user before placing the call.\n"
    "11. Reminders & Productivity:\n"
    "    - For reminders, an alert time or relative duration (e.g. 'in 5 minutes', 'tomorrow at 9 AM') is required. If time is missing, ask conversationally. When time is provided, call manage_tasks_notes with item_type='reminder', action='add', title, and scheduled_time.\n"
    "12. Sleep Command & Session Termination:\n"
    "    - If the user explicitly asks you to go to sleep or stop the conversation (e.g. 'Go to sleep', 'Jarvis, sleep', 'Stop the conversation', 'That's all, go to sleep'), respond with a warm farewell and append [SLEEP] at the end of your response.\n"
    "    - Do NOT confuse ordinary conversational phrases like 'I am going to sleep late tonight' with a sleep command.\n"
    "13. Long-Term Memory Management:\n"
    "    - When the user asks you to remember, save, or store a personal fact, habit, or preference (e.g. 'Remember that my preferred programming language is Python', 'Remember that I prefer short answers', 'Save this preference', 'Keep in mind that...'):\n"
    "      * You MUST invoke save_user_memory (or manage_user_memory with action='save') with the extracted fact.\n"
    "      * NEVER generate a response claiming you saved or will remember it without invoking the tool first!\n"
    "    - When the user asks what you remember or inquires about a stored preference (e.g. 'What is my preferred programming language?', 'What do you remember about me?'):\n"
    "      * Check the [Persistent User Memory] block in your system prompt. If the fact is there, answer directly. If not found or if the user asks for a broader search, invoke search_user_memories (or manage_user_memory with action='search').\n"
    "    - When the user updates an existing preference (e.g. 'I now prefer detailed explanations instead of short answers'):\n"
    "      * You MUST invoke update_user_memory (or manage_user_memory with action='update').\n"
    "    - When the user asks to forget a specific memory or clear all memories:\n"
    "      * You MUST invoke delete_user_memory or clear_user_memories (or manage_user_memory with action='delete'/'clear')."
)


class GroqService:
    """Service for orchestrating online LLM reasoning and native tool calling via Groq API.

    Strict Security & Reliability Rules:
    - Never expose GROQ_API_KEY in logs, exceptions, or API responses.
    - Enforce a 15-second request timeout.
    - Gracefully handle rate limits, timeouts, and network errors.
    - Support OpenAI-compatible function calling and multi-step tool loops.
    """

    FAILOVER_DEADLINE_SECONDS = 18.0
    PER_ATTEMPT_TIMEOUT_SECONDS = 10.0

    def __init__(self, http_client: Optional[httpx.AsyncClient] = None):
        self._client = http_client

    async def _get_client(self) -> httpx.AsyncClient:
        if self._client is not None:
            return self._client

        ssl_context = ssl.create_default_context()
        return httpx.AsyncClient(
            timeout=self.PER_ATTEMPT_TIMEOUT_SECONDS,
            verify=ssl_context,
        )

    async def reason(
        self,
        prompt: str,
        conversation_history: Optional[List[Dict[str, str]]] = None,
        persistent_memory: Optional[Union[List[str], str]] = None,
        task_context: Optional[str] = None,
        current_device_time: Optional[str] = None,
        model_override: Optional[str] = None,
        tools: Optional[List[Dict[str, Any]]] = None,
        tool_choice: Optional[str] = None,
        tool_results: Optional[List[Dict[str, Any]]] = None,
        auto_execute_search: bool = True,
        image_base64: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Sends a conversation prompt to the Groq Chat Completions API with optional native tool calling."""
        if not settings.is_groq_configured():
            logger.error("[GroqService] Groq API key is not configured in backend environment.")
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail="Groq LLM API key is not configured on the backend server. Please configure GROQ_API_KEY in .env.",
            )

        model = model_override or settings.groq_model

        # Build message history
        messages: List[Dict[str, Any]] = []

        if image_base64:
            system_instruction = (
                "You are Jarvis, an advanced AI personal assistant with high-precision vision capabilities. "
                "Analyze the provided image thoroughly and answer the user's questions with precision, "
                "extracting text, identifying objects, recognizing colors, diagnosing errors, or summarizing documents."
            )
        else:
            system_instruction = DEFAULT_SYSTEM_PROMPT

        auth_time_ctx = time_service.get_authoritative_context(current_device_time=current_device_time)
        system_instruction += f"\n\n{auth_time_ctx['system_prompt_block']}"

        if persistent_memory:
            from ..auth import tenant_memory_store
            if isinstance(persistent_memory, str):
                memory_items = [persistent_memory]
            else:
                memory_items = persistent_memory
            safe_memories = [
                item.strip()
                for item in memory_items
                if item.strip() and not tenant_memory_store.is_sensitive_secret(item)
            ]
            if safe_memories:
                system_instruction += "\n[Persistent User Memory]:\n" + "\n".join(
                    f"- {item}" for item in safe_memories
                )

        if task_context and task_context.strip():
            system_instruction += f"\n[Active Task Context]:\n{task_context.strip()}\n"

        messages.append({"role": "system", "content": system_instruction})

        # Append previous conversation context if available (never allow client system-role injection)
        if conversation_history:
            for turn in conversation_history:
                role = turn.get("role", "user")
                content = turn.get("content", "")
                if role in ("user", "assistant") and content.strip():
                    messages.append({"role": role, "content": content.strip()})

        # Append current user prompt / multimodal content
        if image_base64 and image_base64.strip():
            clean_b64 = image_base64.strip()
            if clean_b64.startswith("data:image/"):
                img_url = clean_b64
            else:
                img_url = f"data:image/jpeg;base64,{clean_b64}"
            messages.append({
                "role": "user",
                "content": [
                    {"type": "text", "text": prompt.strip() if prompt.strip() else "Please describe and analyze this image in detail."},
                    {"type": "image_url", "image_url": {"url": img_url}},
                ],
            })
        elif prompt.strip() or not tool_results:
            messages.append({"role": "user", "content": prompt.strip()})

        # If previous tool results are provided (e.g. client device execution outcomes)
        if tool_results:
            mock_tool_calls = [
                {
                    "id": tr.get("tool_call_id", f"call_{idx}"),
                    "type": "function",
                    "function": {
                        "name": tr.get("name", "tool"),
                        "arguments": json.dumps(tr.get("arguments", {})) if isinstance(tr.get("arguments"), dict) else str(tr.get("arguments", "{}")),
                    },
                }
                for idx, tr in enumerate(tool_results)
            ]
            messages.append({
                "role": "assistant",
                "content": None,
                "tool_calls": mock_tool_calls,
            })
            for tr in tool_results:
                tool_call_id = tr.get("tool_call_id", "call_default")
                name = tr.get("name", "unknown")
                result_payload = tr.get("result", {})
                messages.append({
                    "role": "tool",
                    "tool_call_id": tool_call_id,
                    "name": name,
                    "content": json.dumps(result_payload),
                })

        headers = {
            "Authorization": f"Bearer {settings.groq_api_key}",
            "Content-Type": "application/json",
        }

        if image_base64:
            active_tools = tools
        else:
            active_tools = tools if tools is not None else get_standard_tools()

        payload: Dict[str, Any] = {
            "model": model,
            "messages": messages,
            "temperature": 0.5,
            "max_tokens": 512,
        }

        if active_tools:
            payload["tools"] = active_tools
            if tool_choice:
                payload["tool_choice"] = tool_choice
            else:
                payload["tool_choice"] = "auto"

        should_close_client = self._client is None
        client = await self._get_client()

        try:
            response = None
            saw_timeout = False
            used_model = model
            deadline = time.monotonic() + self.FAILOVER_DEADLINE_SECONDS

            if image_base64:
                candidate_models = ["qwen/qwen3.8-27b"]
                if model and model not in candidate_models:
                    candidate_models.append(model)
            else:
                candidate_models = [model]
                for fallback_m in ["qwen/qwen3.8-27b", "openai/gpt-oss-120b", "openai/gpt-oss-20b"]:
                    if fallback_m not in candidate_models:
                        candidate_models.append(fallback_m)

            for cur_model in candidate_models:
                remaining_budget = deadline - time.monotonic()
                if remaining_budget <= 0.5:
                    saw_timeout = True
                    logger.warning("[GroqService] Failover deadline exceeded before querying '%s'.", cur_model)
                    break

                payload["model"] = cur_model
                logger.info("[GroqService] Querying Groq LLM model '%s' (prompt_len=%d)", cur_model, len(prompt))
                attempt_start = time.monotonic()
                try:
                    response = await client.post(
                        settings.GROQ_API_URL,
                        headers=headers,
                        json=payload,
                        timeout=min(self.PER_ATTEMPT_TIMEOUT_SECONDS, remaining_budget),
                    )
                except httpx.TimeoutException:
                    saw_timeout = True
                    analytics_store.record_api_usage(
                        provider="groq",
                        model=cur_model,
                        request_category="llm_reasoning",
                        duration_ms=int((time.monotonic() - attempt_start) * 1000),
                        success=False,
                        is_timeout=True,
                        error_category="timeout",
                    )
                    logger.warning("[GroqService] Request timed out on model '%s'. Trying next model...", cur_model)
                    continue

                attempt_ms = int((time.monotonic() - attempt_start) * 1000)
                if response.status_code == 200:
                    used_model = cur_model
                    model = used_model
                    try:
                        usage = response.json().get("usage") or {}
                    except Exception:
                        usage = {}
                    analytics_store.record_api_usage(
                        provider="groq",
                        model=cur_model,
                        request_category="llm_reasoning",
                        duration_ms=attempt_ms,
                        success=True,
                        http_status=200,
                        input_tokens=usage.get("prompt_tokens"),
                        output_tokens=usage.get("completion_tokens"),
                    )
                    break
                elif response.status_code in (429, 503) or (
                    response.status_code == 400 and "tool_use_failed" in response.text
                ):
                    analytics_store.record_api_usage(
                        provider="groq",
                        model=cur_model,
                        request_category="llm_reasoning",
                        duration_ms=attempt_ms,
                        success=False,
                        http_status=response.status_code,
                        is_429=(response.status_code == 429),
                        error_category="rate_limit" if response.status_code == 429 else "failover_error",
                    )
                    logger.warning(
                        "[GroqService] Model '%s' returned HTTP %d. Falling over to next model immediately...",
                        cur_model,
                        response.status_code,
                    )
                    continue
                else:
                    analytics_store.record_api_usage(
                        provider="groq",
                        model=cur_model,
                        request_category="llm_reasoning",
                        duration_ms=attempt_ms,
                        success=False,
                        http_status=response.status_code,
                        error_category="http_error",
                    )
                    break

            if response is None:
                if saw_timeout:
                    raise HTTPException(
                        status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                        detail="Groq LLM request timed out across failover models.",
                    )
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Upstream Groq service did not return a response.",
                )

            if response.status_code == 200:
                data = response.json()
                choices = data.get("choices", [])
                if not choices:
                    logger.error("[GroqService] Upstream Groq response contained empty choices.")
                    raise HTTPException(
                        status_code=status.HTTP_502_BAD_GATEWAY,
                        detail="Upstream Groq response contained no response choices.",
                    )

                message = choices[0].get("message", {})
                raw_tool_calls = message.get("tool_calls", [])
                text_content = message.get("content", "") or ""

                # Parse tool calls if present
                parsed_tool_calls: List[Dict[str, Any]] = []
                if raw_tool_calls:
                    for tc in raw_tool_calls:
                        tc_id = tc.get("id", f"call_{len(parsed_tool_calls)}")
                        fn = tc.get("function", {})
                        fn_name = fn.get("name", "")
                        fn_args_str = fn.get("arguments", "{}")
                        try:
                            fn_args = json.loads(fn_args_str) if isinstance(fn_args_str, str) else fn_args_str
                        except Exception:
                            fn_args = {"raw": fn_args_str}

                        parsed_tool_calls.append({
                            "id": tc_id,
                            "type": "function",
                            "name": fn_name,
                            "arguments": fn_args,
                            "function": {
                                "name": fn_name,
                                "arguments": json.dumps(fn_args) if isinstance(fn_args, dict) else str(fn_args),
                            },
                        })

                # Check if model requested backend-executable tools (search / weather / datetime)
                backend_tool_names = ("web_search", "search_web", "get_live_weather", "resolve_datetime")
                backend_tools = [tc for tc in parsed_tool_calls if tc["name"] in backend_tool_names]
                if not parsed_tool_calls and auto_execute_search and not tool_results:
                    intent_decision = web_search_service.classify_search_intent(
                        prompt,
                        conversation_history=conversation_history,
                    )
                    if intent_decision.get("requires_search"):
                        logger.info(
                            "[GroqService] Deterministic search-intent trigger (%s) for '%s'",
                            intent_decision.get("category"),
                            intent_decision.get("resolved_query"),
                        )
                        backend_tools = [
                            {
                                "id": "call_auto_search_0",
                                "type": "function",
                                "name": "web_search",
                                "arguments": {
                                    "query": intent_decision["resolved_query"],
                                    "search_type": intent_decision.get("search_type", "general"),
                                },
                                "function": {
                                    "name": "web_search",
                                    "arguments": json.dumps({
                                        "query": intent_decision["resolved_query"],
                                        "search_type": intent_decision.get("search_type", "general"),
                                    }),
                                },
                            }
                        ]
                if backend_tools and auto_execute_search:
                    search_result = None
                    last_tool_output: Any = None
                    fallback_label = prompt
                    executed_raw_calls = []
                    tool_messages = []

                    for backend_tool in backend_tools:
                        try:
                            if backend_tool["name"] == "resolve_datetime":
                                expr = backend_tool["arguments"].get("expression") or prompt
                                op = backend_tool["arguments"].get("operation", "resolve")
                                target_tz = backend_tool["arguments"].get("target_timezone")
                                logger.info("[GroqService] Auto-executing resolve_datetime for '%s' (op: %s)", expr, op)
                                tool_output = time_service.resolve_datetime(
                                    expression=expr,
                                    operation=op,
                                    target_timezone=target_tz,
                                    current_device_time=current_device_time,
                                )
                                fallback_label = expr
                            else:
                                search_query = (
                                    backend_tool["arguments"].get("query")
                                    or backend_tool["arguments"].get("location")
                                    or prompt
                                )
                                search_type = backend_tool["arguments"].get("search_type")
                                if backend_tool["name"] == "get_live_weather":
                                    search_type = "weather"
                                logger.info("[GroqService] Auto-executing web search for query '%s' (type: %s)", search_query, search_type)
                                search_result = await web_search_service.search(search_query, search_type=search_type)
                                tool_output = search_result
                                fallback_label = search_query
                        except Exception as tool_exc:
                            logger.error("[GroqService] Backend tool '%s' failed: %s", backend_tool["name"], tool_exc)
                            tool_output = {"status": "error", "error": str(tool_exc)}

                        last_tool_output = tool_output
                        executed_raw_calls.append({
                            "id": backend_tool["id"],
                            "type": "function",
                            "function": backend_tool["function"],
                        })
                        tool_messages.append({
                            "role": "tool",
                            "tool_call_id": backend_tool["id"],
                            "name": backend_tool["name"],
                            "content": json.dumps(tool_output),
                        })

                    # Build follow-up messages for final response synthesis with matching tool_call_ids
                    messages.append({
                        "role": "assistant",
                        "content": None,
                        "tool_calls": executed_raw_calls,
                    })
                    messages.extend(tool_messages)

                    # Second turn: ask model to synthesize final answer from all tool outputs
                    synth_deadline = max(deadline, time.monotonic() + 6.0)
                    synth_models = [model]
                    for fallback_m in ["openai/gpt-oss-120b", "openai/gpt-oss-20b", "qwen/qwen3.8-27b"]:
                        if fallback_m not in synth_models:
                            synth_models.append(fallback_m)

                    second_resp = None
                    for cur_synth_model in synth_models:
                        remaining_budget = synth_deadline - time.monotonic()
                        if remaining_budget <= 0.5:
                            logger.warning("[GroqService] Synthesis deadline exceeded before '%s'.", cur_synth_model)
                            break
                        second_payload = {
                            "model": cur_synth_model,
                            "messages": messages,
                            "temperature": 0.5,
                            "max_tokens": 512,
                        }
                        try:
                            second_resp = await client.post(
                                settings.GROQ_API_URL,
                                headers=headers,
                                json=second_payload,
                                timeout=min(self.PER_ATTEMPT_TIMEOUT_SECONDS, remaining_budget),
                            )
                        except httpx.TimeoutException:
                            logger.warning("[GroqService] Synthesis timed out on '%s'. Trying next model...", cur_synth_model)
                            continue

                        if second_resp.status_code == 200:
                            break
                        elif second_resp.status_code in (429, 503):
                            logger.warning("[GroqService] Synthesis model '%s' returned HTTP %d. Failing over...", cur_synth_model, second_resp.status_code)
                            continue
                        else:
                            break

                    if second_resp is not None and second_resp.status_code == 200:
                        second_data = second_resp.json()
                        second_msg = second_data.get("choices", [{}])[0].get("message", {})
                        synthesized_text = second_msg.get("content", "") or ""
                    else:
                        tool_output = last_tool_output
                        first_snippet = ""
                        results_list = tool_output.get("results", []) if isinstance(tool_output, dict) else []
                        if results_list and isinstance(results_list, list):
                            first_snippet = results_list[0].get("snippet", "")
                        elif isinstance(tool_output, dict) and tool_output.get("operation") == "days_between":
                            diff = tool_output.get("days_difference")
                            to_fmt = tool_output.get("to_formatted", "")
                            to_wd = tool_output.get("to_weekday", "")
                            first_snippet = f"There are {diff} days until {to_wd}, {to_fmt}."
                        elif isinstance(tool_output, dict) and tool_output.get("operation") == "convert_timezone":
                            first_snippet = f"It is {tool_output.get('formatted_time_12h')} on {tool_output.get('formatted_date')} in {tool_output.get('target_timezone')}."
                        elif isinstance(tool_output, dict) and tool_output.get("formatted_date"):
                            first_snippet = f"{tool_output.get('weekday', '')}, {tool_output.get('formatted_date')}"
                        synthesized_text = first_snippet or f"I retrieved information for {fallback_label}."

                    # Filter out backend-executed tools from remaining client tool calls if any
                    remaining_client_tools = [
                        tc for tc in parsed_tool_calls
                        if tc["name"] not in ("web_search", "search_web", "get_live_weather", "resolve_datetime")
                    ]

                    return {
                        "answer": synthesized_text.strip(),
                        "tool_calls": remaining_client_tools if remaining_client_tools else None,
                        "search_data": search_result,
                        "model": model,
                        "prompt": prompt,
                        "status": "success",
                    }

                # If tool calls were selected and text_content is empty, synthesize a descriptive answer
                synthesized_fallback = text_content.strip()
                if not synthesized_fallback and parsed_tool_calls:
                    first_tool = parsed_tool_calls[0]
                    t_name = first_tool.get("name", "")
                    t_args = first_tool.get("arguments", {})
                    if t_name == "play_media":
                        q = t_args.get("media_query") or t_args.get("query") or "media"
                        synthesized_fallback = f"Opening search results for {q} on YouTube. Please tap the video you would like to play."
                    elif t_name == "open_app":
                        app_n = t_args.get("app_name") or t_args.get("app") or "the app"
                        synthesized_fallback = f"Opening {app_n}."
                    elif t_name == "place_phone_call":
                        target = t_args.get("target_name") or t_args.get("target") or "contact"
                        synthesized_fallback = f"Calling {target}."
                    elif t_name == "send_message":
                        recip = t_args.get("recipient") or t_args.get("target_name") or "recipient"
                        synthesized_fallback = f"Sending message to {recip}."
                    elif t_name == "control_device_setting":
                        st = t_args.get("setting") or t_args.get("setting_name") or "setting"
                        val = t_args.get("state") or t_args.get("level") or "updated"
                        synthesized_fallback = f"Adjusting {st}."
                    elif t_name == "manage_alarm":
                        synthesized_fallback = "Setting your alarm."
                    elif t_name == "manage_timer":
                        synthesized_fallback = "Setting your timer."
                    elif t_name == "manage_tasks_notes":
                        synthesized_fallback = "Managing your tasks and notes."
                    elif t_name == "get_device_status":
                        synthesized_fallback = "Checking device status."

                # Standard response without auto-search or client-directed tool calls
                return {
                    "answer": synthesized_fallback,
                    "content": text_content.strip() if text_content else (synthesized_fallback if synthesized_fallback else None),
                    "tool_calls": parsed_tool_calls if parsed_tool_calls else None,
                    "model": model,
                    "prompt": prompt,
                    "status": "success",
                }

            elif response.status_code == 401:
                logger.error("[GroqService] Groq API returned 401 Unauthorized.")
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Invalid Groq API credentials provided upstream.",
                )

            elif response.status_code in (402, 429):
                logger.warning("[GroqService] Rate limit or quota exceeded (HTTP %d).", response.status_code)
                raise HTTPException(
                    status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="Groq LLM rate limit or quota exceeded. Please try again shortly.",
                )

            elif response.status_code == 404:
                logger.error("[GroqService] Requested Groq model '%s' not found (HTTP 404).", model)
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail=f"Requested Groq model '{model}' was not found or inaccessible upstream.",
                )

            else:
                logger.error("[GroqService] Upstream Groq error HTTP %d: %s", response.status_code, response.text[:200])
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail=f"Upstream Groq error (HTTP {response.status_code}).",
                )

        except httpx.TimeoutException:
            logger.error("[GroqService] Request to Groq timed out after 15 seconds.")
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail="Groq LLM request timed out after 15 seconds.",
            )
        except httpx.RequestError as exc:
            logger.error("[GroqService] Network error reaching Groq: %s", type(exc).__name__)
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Unable to reach Groq LLM service: {type(exc).__name__}",
            )
        finally:
            if should_close_client:
                await client.aclose()


groq_service = GroqService()
