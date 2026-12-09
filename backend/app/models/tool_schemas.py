from typing import Dict, Any, List, Optional
from pydantic import BaseModel, Field


class ToolParameter(BaseModel):
    type: str
    description: str
    enum: Optional[List[str]] = None


class ToolDefinition(BaseModel):
    name: str
    description: str
    parameters: Dict[str, Any]


class ToolCall(BaseModel):
    id: str
    type: str = "function"
    function: Dict[str, Any]


class ToolResult(BaseModel):
    tool_call_id: str
    name: str
    result: Dict[str, Any]


def get_standard_tools() -> List[Dict[str, Any]]:
    """Returns the OpenAI-compatible tool specifications for Groq function calling."""
    return [
        {
            "type": "function",
            "function": {
                "name": "web_search",
                "description": (
                    "Search the internet for current events, latest news, real-time weather, "
                    "facts, sports scores, stock prices, or information not present in trained knowledge."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "query": {
                            "type": "string",
                            "description": "Specific search query (e.g. 'current weather Bengaluru', 'latest tech news')",
                        },
                        "search_type": {
                            "type": "string",
                            "enum": ["general", "weather", "news", "factual"],
                            "description": "Optional search category hint.",
                        },
                    },
                    "required": ["query"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "get_live_weather",
                "description": (
                    "Retrieve real-time meteorological conditions, temperature, feels-like, "
                    "humidity, precipitation, wind, and multi-day forecast for any city or location worldwide."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "location": {
                            "type": "string",
                            "description": "City or location name (e.g. 'Hosur', 'Bengaluru', 'Tokyo', 'London').",
                        },
                    },
                    "required": ["location"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "resolve_datetime",
                "description": (
                    "Deterministically resolve relative dates, calendar arithmetic, day-count differences, "
                    "weekday lookups, and timezone conversions using the authoritative system clock and timezone. "
                    "Use this for expressions like 'tomorrow', 'day after tomorrow', 'this Monday', 'next Monday', "
                    "'last Friday', 'coming Friday', 'next week', 'next month', 'in 2 hours', '3 days ago', "
                    "'at 5 PM tomorrow', 'how many days until December 25', or converting timezones."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "expression": {
                            "type": "string",
                            "description": "The date/time expression or question to resolve (e.g. 'next Monday', 'how many days until 2026-12-25', 'at 5 PM tomorrow', '5 PM IST to PST').",
                        },
                        "operation": {
                            "type": "string",
                            "enum": ["resolve", "days_between", "convert_timezone"],
                            "description": "Type of date/time calculation. Defaults to 'resolve'.",
                        },
                        "target_timezone": {
                            "type": "string",
                            "description": "Optional target IANA timezone or abbreviation for conversion (e.g. 'America/New_York', 'PST', 'UTC').",
                        },
                    },
                    "required": ["expression"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "open_app",
                "description": (
                    "Launch an installed Android application by name (e.g. 'settings', 'camera', 'calculator'). "
                    "DO NOT call this tool if the user request involves sending an email, writing a message, or playing media "
                    "(e.g. 'Open Gmail and send an update', 'Open WhatsApp and message Mom', 'Open YouTube and play jazz'). "
                    "Use manage_email, send_message, or play_media instead."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "app_name": {
                            "type": "string",
                            "description": "Name of the application to open (e.g. 'calculator', 'settings', 'camera')",
                        }
                    },
                    "required": ["app_name"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "control_device_setting",
                "description": "Control hardware features and device settings such as flashlight, volume, Wi-Fi, Bluetooth, or screen.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "setting": {
                            "type": "string",
                            "enum": ["flashlight", "volume", "wifi", "bluetooth", "camera", "display", "sound"],
                            "description": "The target device setting or hardware component.",
                        },
                        "state": {
                            "type": "string",
                            "enum": ["on", "off", "toggle", "open"],
                            "description": "Desired state for toggles like flashlight, Wi-Fi, or Bluetooth.",
                        },
                        "level": {
                            "type": "integer",
                            "description": "Optional level percentage (0 to 100) for volume or brightness.",
                        },
                    },
                    "required": ["setting"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "get_device_status",
                "description": "Inspect the device's hardware status including battery level, Wi-Fi connection, or volume level.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "feature": {
                            "type": "string",
                            "enum": ["battery", "wifi", "bluetooth", "volume", "time"],
                            "description": "The device status feature to check.",
                        }
                    },
                    "required": ["feature"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "search_contacts",
                "description": "Search the user's contacts to find phone numbers or contact details.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "name_query": {
                            "type": "string",
                            "description": "Name of the contact to find (e.g. 'Rahul', 'Mom', 'Saranya')",
                        }
                    },
                    "required": ["name_query"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "place_phone_call",
                "description": "Open the dialer or initiate a phone call to a contact or phone number.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "target_name": {
                            "type": "string",
                            "description": "Name of the person to call (e.g. 'Saranya', 'Mom')",
                        },
                        "phone_number": {
                            "type": "string",
                            "description": "Optional direct phone number to dial.",
                        },
                        "confirmation": {
                            "type": "boolean",
                            "description": "Must be true ONLY after the user explicitly confirms placing the call.",
                        },
                    },
                    "required": ["target_name"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "send_message",
                "description": "Send an SMS or WhatsApp message to a recipient. Requires confirmation before sending.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "recipient": {
                            "type": "string",
                            "description": "Contact name or phone number of the recipient.",
                        },
                        "message": {
                            "type": "string",
                            "description": "Body text of the message to be sent.",
                        },
                        "platform": {
                            "type": "string",
                            "enum": ["sms", "whatsapp"],
                            "description": "Messaging platform to use (default: sms).",
                        },
                        "confirmation": {
                            "type": "boolean",
                            "description": "Must be true ONLY after the user explicitly confirms sending this message.",
                        },
                    },
                    "required": ["recipient", "message"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "manage_alarm",
                "description": (
                    "Set a new alarm clock or show existing alarms on the device. "
                    "Extract the exact hour (0-23 in 24-hour format) and minutes (0-59) from natural language time expressions "
                    "(e.g. '7 PM' -> hour: 19, minutes: 0; '6:30 AM' -> hour: 6, minutes: 30; 'wake me up at 8' -> hour: 8, minutes: 0). "
                    "Also supports updating or correcting an in-flight alarm time."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["set", "show", "cancel", "update"],
                            "description": "Whether to set, show, cancel, or update an alarm.",
                        },
                        "hour": {
                            "type": "integer",
                            "description": "Hour of the alarm (0-23 in 24-hour format).",
                        },
                        "minutes": {
                            "type": "integer",
                            "description": "Minutes of the alarm (0-59).",
                        },
                        "label": {
                            "type": "string",
                            "description": "Optional label or description for the alarm.",
                        },
                        "confirmation": {
                            "type": "boolean",
                            "description": "Must be true ONLY after the user explicitly confirms setting, updating, or cancelling the alarm.",
                        },
                    },
                    "required": ["action"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "manage_timer",
                "description": "Start a countdown timer on the Android device.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["start", "show"],
                            "description": "Whether to start a timer or show timers.",
                        },
                        "duration_seconds": {
                            "type": "integer",
                            "description": "Duration of timer in seconds (e.g. 300 for 5 minutes).",
                        },
                        "label": {
                            "type": "string",
                            "description": "Optional label for the timer.",
                        },
                    },
                    "required": ["action"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "manage_calendar",
                "description": "View today's or upcoming calendar events, or schedule a new event in the user's calendar.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["list", "query", "create", "open"],
                            "description": "Whether to list/query events, open calendar, or create a new event.",
                        },
                        "title": {
                            "type": "string",
                            "description": "Title of the calendar event (for create).",
                        },
                        "start_iso": {
                            "type": "string",
                            "description": "Start time in ISO format (e.g. 2026-11-21T10:00:00).",
                        },
                        "end_iso": {
                            "type": "string",
                            "description": "End time in ISO format (e.g. 2026-11-21T11:00:00).",
                        },
                        "confirmation": {
                            "type": "boolean",
                            "description": "Must be true ONLY after the user explicitly confirms creating a calendar event.",
                        },
                    },
                    "required": ["action"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "manage_tasks_notes",
                "description": (
                    "Manage personal reminders, tasks, and notes in persistent storage. "
                    "For reminders, scheduled_time specifies when to alert the user."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["add", "list", "complete", "delete"],
                            "description": "The productivity action to execute.",
                        },
                        "item_type": {
                            "type": "string",
                            "enum": ["reminder", "task", "note"],
                            "description": "Type of item to manage.",
                        },
                        "item_text": {
                            "type": "string",
                            "description": "Content or title of the reminder, task, or note.",
                        },
                        "item_id": {
                            "type": "string",
                            "description": "Optional unique identifier for completing or deleting an existing item.",
                        },
                        "scheduled_time": {
                            "type": "string",
                            "description": (
                                "Target time, date, or relative duration for reminders (e.g. 'in 2 minutes', 'tomorrow at 10 AM', '2026-11-23T15:00:00'). "
                                "If the user did not specify any time or duration for a reminder, DO NOT call this tool; ask the user when they want to be reminded instead."
                            ),
                        },
                    },
                    "required": ["action", "item_type"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "play_media",
                "description": "Play music, videos, or songs on YouTube or Spotify.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "media_query": {
                            "type": "string",
                            "description": "Search query for song, video, or artist.",
                        },
                        "app": {
                            "type": "string",
                            "enum": ["youtube", "spotify"],
                            "description": "Target media application.",
                        },
                    },
                    "required": ["media_query"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "manage_email",
                "description": (
                    "Compose, draft, review, update, undo, or send an email on the user's device. "
                    "In natural conversation, collect the recipient, subject, and body across multiple turns, supporting dynamic updates or corrections. "
                    "If the user asks Jarvis to write the subject or body, generate professional content from context without inventing project details. "
                    "NEVER call this tool with missing fields or 'No Subject'. Only invoke action='read_draft' when recipient, subject, and body are ALL valid and non-empty. "
                    "Action 'read_draft' reads the completed draft aloud and asks the user for confirmation. "
                    "Action 'send' dispatches the email after the user explicitly authorizes sending. "
                    "Action 'update' modifies specific fields of the active draft. "
                    "Action 'undo' reverts the last draft modification. "
                    "Action 'delete' discards the draft."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["compose", "send", "read_draft", "update", "undo", "delete"],
                            "description": "The email action to perform ('read_draft' when draft is complete, 'send' when user authorizes sending, 'update' for draft edits).",
                        },
                        "recipient": {
                            "type": "string",
                            "description": "Recipient email address (e.g. 'manager@example.com').",
                        },
                        "subject": {
                            "type": "string",
                            "description": "Subject line of the email.",
                        },
                        "body": {
                            "type": "string",
                            "description": "Full text body of the email.",
                        },
                        "app": {
                            "type": "string",
                            "description": "Target email application (e.g. 'gmail').",
                        },
                        "confirmation": {
                            "type": "boolean",
                            "description": "Must be true ONLY after the user explicitly authorizes sending the email.",
                        },
                    },
                    "required": ["action"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "search_travel_options",
                "description": (
                    "Search bus or travel options between cities (e.g. for RedBus travel assistance). "
                    "Retrieves real schedules, operators, and fare ranges, and can launch the RedBus application."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "source": {
                            "type": "string",
                            "description": "Origin city or location (e.g. 'Hosur').",
                        },
                        "destination": {
                            "type": "string",
                            "description": "Destination city (e.g. 'Madurai').",
                        },
                        "date": {
                            "type": "string",
                            "description": "Travel date or relative date (e.g. 'tomorrow', 'today', '2026-11-24').",
                        },
                        "mode": {
                            "type": "string",
                            "enum": ["bus", "train", "flight"],
                            "description": "Mode of transportation (default: bus).",
                        },
                    },
                    "required": ["source", "destination"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "save_user_memory",
                "description": (
                    "Save a persistent fact, preference, habit, or detail about the user for future conversations "
                    "(e.g. 'Remember that I prefer short answers', 'Remember that my preferred programming language is Python', "
                    "'Keep this in mind: I work night shifts')."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "fact": {
                            "type": "string",
                            "description": "The exact user preference, fact, or detail to remember permanently.",
                        },
                        "category": {
                            "type": "string",
                            "description": "Optional category tag (e.g. preference, identity, habit, work).",
                        },
                    },
                    "required": ["fact"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "search_user_memories",
                "description": (
                    "Retrieve, search, or list saved user memories, preferences, and personal details. "
                    "If query is provided, searches for memories matching the query; if query is omitted or empty, lists all saved memories "
                    "(e.g. 'What do you remember about me?', 'What's my preferred programming language?', 'Do you remember my answer style?')."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "query": {
                            "type": "string",
                            "description": "Optional search keyword or topic (e.g. 'programming language', 'answer style', 'coffee'). Leave empty to list all memories.",
                        },
                    },
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "update_user_memory",
                "description": (
                    "Update or replace an existing saved user memory or preference with new information "
                    "(e.g. 'I now prefer detailed explanations instead of short answers', 'That's changed now, my preferred airline is Emirates')."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "target_query": {
                            "type": "string",
                            "description": "The keyword, topic, or previous fact identifying the memory to update.",
                        },
                        "new_fact": {
                            "type": "string",
                            "description": "The new updated preference or fact to store.",
                        },
                    },
                    "required": ["target_query", "new_fact"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "delete_user_memory",
                "description": (
                    "Delete or forget a specific saved user memory or preference matching the target query "
                    "(e.g. 'Forget that I prefer short answers', 'Forget my previous programming language preference', 'Remove that information from your memory')."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "target_query": {
                            "type": "string",
                            "description": "The keyword, topic, or specific fact identifying the memory to forget.",
                        },
                    },
                    "required": ["target_query"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "clear_user_memories",
                "description": (
                    "Permanently erase and forget all saved user memories and preferences "
                    "(e.g. 'Forget everything you remember about me', 'Clear all my memories'). "
                    "THIS ACTION REQUIRES EXPLICIT USER CONFIRMATION BEFORE EXECUTION."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "confirmation": {
                            "type": "boolean",
                            "description": "Whether user has confirmed clearing all memories.",
                        },
                    },
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "manage_user_memory",
                "description": (
                    "Manage user long-term memory: save, search, update, delete, or clear personal facts and preferences."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["save", "search", "list", "update", "delete", "clear"],
                            "description": "The memory operation to execute.",
                        },
                        "fact": {
                            "type": "string",
                            "description": "The fact or preference to save, or the new fact for update.",
                        },
                        "target_query": {
                            "type": "string",
                            "description": "The search or identification query for search, update, or delete.",
                        },
                        "new_fact": {
                            "type": "string",
                            "description": "The replacement fact for update action.",
                        },
                        "confirmation": {
                            "type": "boolean",
                            "description": "Must be true ONLY after the user explicitly confirms clearing all memories.",
                        },
                    },
                    "required": ["action"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "control_active_media",
                "description": "Control currently playing media playback (play, pause, resume, next, previous, stop).",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "action": {
                            "type": "string",
                            "enum": ["play", "pause", "resume", "next", "previous", "stop"],
                            "description": "Media transport control command.",
                        }
                    },
                    "required": ["action"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "read_screen",
                "description": (
                    "Read visible text, titles, and numbered clickable items on the current mobile screen "
                    "(e.g. YouTube search results, app screens, lists). Call this when the user asks what is on "
                    "screen or wants to select or tap a specific item on display."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {},
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "tap_screen_item",
                "description": (
                    "Tap an item on the current mobile screen by 1-based index from read_screen "
                    "(e.g. 2 for the second song/video) or by matching visible text/title."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "index": {
                            "type": "integer",
                            "description": "1-based index of the item from read_screen.",
                        },
                        "query": {
                            "type": "string",
                            "description": "Visible text or title substring to match and tap.",
                        },
                        "x": {
                            "type": "integer",
                            "description": "Optional X screen coordinate to tap.",
                        },
                        "y": {
                            "type": "integer",
                            "description": "Optional Y screen coordinate to tap.",
                        },
                    },
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "scroll_screen",
                "description": "Scroll the current mobile screen down, up, left, or right.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "direction": {
                            "type": "string",
                            "enum": ["down", "up", "left", "right"],
                            "description": "Direction to scroll.",
                        }
                    },
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "open_accessibility_settings",
                "description": (
                    "Open Android Accessibility settings so the user can enable SiriBot Screen Assistant "
                    "when read_screen or tap_screen_item reports needs_permission=true."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {},
                },
            },
        },
    ]


def _to_gemini_schema(schema: Dict[str, Any]) -> Dict[str, Any]:
    """Converts OpenAI-style JSON Schema to Gemini FunctionDeclaration Schema."""
    converted: Dict[str, Any] = {}
    raw_type = schema.get("type")
    if isinstance(raw_type, str):
        converted["type"] = raw_type.upper()
    if "description" in schema:
        converted["description"] = schema["description"]
    if "enum" in schema and isinstance(schema["enum"], list):
        converted["enum"] = list(schema["enum"])
    if "required" in schema and isinstance(schema["required"], list):
        converted["required"] = list(schema["required"])
    if "properties" in schema and isinstance(schema["properties"], dict):
        converted["properties"] = {
            k: _to_gemini_schema(v) if isinstance(v, dict) else v
            for k, v in schema["properties"].items()
        }
    return converted


def get_gemini_function_declarations() -> List[Dict[str, Any]]:
    """Returns all 23 registered tools in Gemini Live format."""
    declarations: List[Dict[str, Any]] = []
    for item in get_standard_tools():
        fn = item.get("function", {})
        if not fn or not fn.get("name"):
            continue
        decl: Dict[str, Any] = {
            "name": fn["name"],
            "description": fn.get("description", ""),
        }
        params = fn.get("parameters")
        if isinstance(params, dict):
            decl["parameters"] = _to_gemini_schema(params)
        declarations.append(decl)

    return declarations
