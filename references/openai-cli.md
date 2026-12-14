# OpenAI CLI
command
```
openai --help
```
response
```
OpenAI CLI  v1.64.0
Use the OpenAI API from your terminal.

USAGE
  openai [GLOBAL FLAGS] COMMAND

START HERE
  openai help setup          Set up your API key.
  openai explore browse      Find commands. Replace browse with a keyword.
  openai admin               Admin commands for keys and limits.
  openai models list         List available models.
  openai help piping         Pipe text, files, and API requests.

SHORTCUTS
  ask                        Ask a question or give instructions for piped text; shortcut for
                             responses ask.
  transcribe                 Convert audio to text; shortcut for audio transcribe.
  translate                  Translate audio to English text; shortcut for audio translate.
  speak                      Generate speech from text; shortcut for audio speak.
  projects                   Manage organization projects; shortcut for admin projects.

LOCAL TOOLS
  doctor                     Check configuration sources and optionally test API access
  explore                    Search local CLI commands and examples without running them.
  install                    Install this Windows ZIP for your user
  codex                      Show local Codex CLI instructions and official links
  auth                       Inspect authentication configuration locally
  profile                    Manage saved organization and project settings locally
  tokenizer                  Explore text, token IDs, and bytes locally
  updates                    Choose how this CLI installation receives updates

GENERATE CONTENT
  responses                  Generate and manage model responses.
  chat                       Create and manage Chat Completions.
  completions                Generate text completions from prompts.
  images                     Generate, edit, save, and preview images.
  audio                      Generate speech, transcribe audio, translate live, and create voices.

LIVE AND REALTIME
  live                       Handle Live calls and stored sessions.
  realtime                   Create client secrets and manage Realtime calls.

DATA AND RETRIEVAL
  files                      Upload, inspect, and download files.
  uploads                    Assemble multipart file uploads.
  vector-stores              Index files and search their contents.
  embeddings                 Create embedding vectors from text.
  conversations              Manage stored conversations and their items.

TOOLS AND INTEGRATIONS
  containers                 Manage API containers and their files.
  skills                     Manage remote project skill bundles.
  webhooks                   Create webhook endpoints, choose events, and test delivery.

MODELS AND JOBS
  models                     List and inspect available models.
  batches                    Submit and monitor batches of API requests.

SAFETY AND PROVENANCE
  moderations                Classify potentially harmful text and image inputs.
  content-provenance-checks  Check supported OpenAI image and audio provenance signals.
  safety                     Retrieve safety cases and project alerts.

ADMINISTRATION
  admin                      Manage organization access, projects, usage, and settings.

BETA APIS
  beta                       Browse beta Responses and ChatKit APIs.

OTHER API RESOURCES
  decisions                  Classify or score text and image inputs with structured questions.

COMMAND GROUPS
  costs                      Report organization costs by project or line item.
  setup                      Verify credentials interactively
  org                        Manage project access, inspect keys, and report organization usage
                             and costs.

GLOBAL FLAGS
  Authentication
    --api-key=KEY
      Authenticate API requests. Set OPENAI_API_KEY to keep the key out of
      shell history.
      Env: OPENAI_API_KEY

    --admin-api-key=KEY
      Authenticate organization administration requests. Set OPENAI_ADMIN_KEY;
      a project API key cannot replace an admin key.
      Env: OPENAI_ADMIN_KEY

    --webhook-secret=SECRET
      Webhook signing secret passed to the SDK. The CLI has no webhook
      verification command.
      Env: OPENAI_WEBHOOK_SECRET

    --mtls-client-cert-file=PATH
      PEM client certificate file for mutual TLS (mTLS). Use with
      --mtls-client-key-file. Requires an explicit HTTPS endpoint through
      --base-url or OPENAI_BASE_URL. For certificate chains, put the client
      certificate first, then intermediates.
      Env: OPENAI_MTLS_CLIENT_CERT_FILE

    --mtls-client-key-file=PATH
      PEM private key file matching the mTLS client certificate. Use with
      --mtls-client-cert-file.
      Env: OPENAI_MTLS_CLIENT_KEY_FILE

  Output
    --format=FORMAT
      Choose how results are displayed. Format names are case-insensitive.
      - auto: readable text, including pipes; --transform or --raw-output
        selects JSON handling.
      - text: readable summary.
      - json: full JSON.
      - jsonl: one JSON value per line.
      - yaml: YAML.
      - explore: interactive JSON viewer (JSON when piped).
      - pretty: styled JSON.
      - raw: unformatted JSON.

      For paginated lists, raw returns one API page envelope. It differs from
      --raw-output.
      Default: "auto"

    --format-error=FORMAT
      Choose how errors are displayed on stderr. Uses the same formats as
      --format. Defaults to readable text. Inherits json, jsonl, raw, or yaml
      from --format unless explicitly set. Use json for full API error details.
      With auto, --transform-error selects JSON handling.
      Default: "auto"

    --transform=PATH
      Show part of a JSON result, such as 'id', using GJSON path syntax. For
      paginated lists, the path applies to each item, except in the interactive
      explore viewer. With --format raw, the path applies to the page. If the
      path does not match, keep the original result.

    --transform-error=PATH
      Show part of a JSON error, such as 'message', using GJSON path syntax.
      API and local errors use 'message'; streamed errors can use
      'error.message'. If the path does not match, keep the original error.

    --raw-output, -r
      Print string results without JSON quotes. Useful with --transform. Does
      not change error output.
      Default: false

    --quiet
      Suppress optional feedback. Keep data, help, errors and exit status.
      Overrides verbose.

    --verbose
      Report command details on stderr. Omitted for machine errors; use
      --format-error text to enable.

  Request options
    --base-url=URL
      Send API requests to this endpoint. HTTPS is required except for
      localhost or loopback IP addresses.
      Env: OPENAI_BASE_URL
      Default: https://api.openai.com/v1

    --organization=ID
      Organization ID to send in the OpenAI-Organization request header.
      Env: OPENAI_ORG_ID

    --project=ID
      Project ID to send in the OpenAI-Project request header.
      Env: OPENAI_PROJECT_ID

    --profile=NAME
      Use a saved organization and project for this command (OPENAI_PROFILE);
      empty disables saved defaults

    --header='NAME: VALUE', -H='NAME: VALUE'
      Add an HTTP request header as 'Name: Value'. Repeat for multiple headers;
      the last value for each header name wins. Example: -H 'X-Request-Tag:
      cli-test'.
      Env: OPENAI_CUSTOM_HEADERS
      Environment headers use one 'Name: Value' header per line. Flags override
      matching environment headers.

  Troubleshooting
    --debug
      Log redacted HTTP headers and per-attempt timing to stderr. Use
      --debug-body or --debug-sse for bounded, redacted payload inspection.
      Review logs before sharing.
      Default: false

    --debug-body
      Show redacted JSON request and response structure on stderr. Requires
      --debug when enabled. Non-JSON bodies are omitted.
      Default: false

    --debug-sse
      Inspect escaped, redacted SSE frames on stderr. Requires --debug when
      enabled. Does not change streamed stdout.
      Default: false

    --debug-event-timing
      Time complete observed SSE data frames on stderr. Requires --debug when
      enabled. This does not measure decoded event or output delivery.
      Default: false

    --debug-max-bytes=BYTES
      Bound payload diagnostics per HTTP attempt, in bytes. Requires --debug.
      Range: 1 to 1048576. Does not limit API payloads.
      Default: 16384

    --debug-max-events=COUNT
      Bound SSE frame previews and data-frame timings per HTTP attempt.
      Requires --debug. Range: 1 to 4096. Does not limit streamed events.
      Default: 64

  Other options
    --help, -h
      show help

    --version, -v
      print the version

NOTES
  Command help: openai COMMAND --help
  Interactive search: openai explore
  Help needs no API key or internet.
```
---
## Responses API
command
```
openai help --all responses
```
resppnse
```
NAME
  openai responses - Generate and manage model responses

SYNOPSIS
  openai responses GROUP | COMMAND [--help] [GLOBAL FLAG ...]

ACTIONS
  create                  Creates a model response.
  retrieve                Retrieves a model response with the given ID.
  delete                  Deletes a model response with the given ID.
  cancel                  Cancels a model response with the given ID.
  compact                 Compact a conversation.
  ask                     Ask a question or give instructions for piped text.

COMMAND GROUPS
  input-items             List the input items of a response.
  input-tokens            Count input tokens for a response request.

FLAGS
  --help, -h              show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Command help: openai responses COMMAND --help
  Key setup: openai help setup
```
---
command
```
openai help --all responses create
```
response
```
NAME
  openai responses create - Creates a model response

SYNOPSIS
  openai responses create [FLAGS]

  Read JSON or YAML from a pipe with --request-file -.
    $ echo '{"model":"gpt-5.5","input":"Say hello"}' | openai responses create --request-file -

DESCRIPTION
  Provide text (https://developers.openai.com/api/docs/guides/text) or image
  (https://developers.openai.com/api/docs/guides/images-vision) inputs to
  generate text (https://developers.openai.com/api/docs/guides/text) or JSON
  (https://developers.openai.com/api/docs/guides/structured-outputs) outputs.
  Have the model call your own custom code
  (https://developers.openai.com/api/docs/guides/function-calling) or use
  built-in tools (https://developers.openai.com/api/docs/guides/tools) like web
  search (https://developers.openai.com/api/docs/guides/tools-web-search) or
  file search (https://developers.openai.com/api/docs/guides/tools-file-search)
  to use your own data as input for the model's response.

EXAMPLES
  Create a text response:
    $ openai responses create --input "Say hello"

FLAGS
    --access-programs=TEXT=VALUE
      Domain-specific access programs to use for this request. Can be used more
      than once.
      Default: {}

    --background=BOOLEAN
      Whether to run the model response in the background. Learn more
      (https://developers.openai.com/api/docs/guides/background).
      Default: false

    --background-options=TEXT=VALUE
      Options for background execution on HTTP requests. The 2h and 8h
      completion windows require background: true, Standard processing, and
      stream: false or omitted.

      Can be used more than once.
      Default: {}

    --context-management=VALUE
      Context management configuration for this request.

    --conversation=VALUE
      Text is literal by default. For JSON or YAML, use
      --conversation-structured.

      The conversation that this response belongs to. Items from this
      conversation are prepended to input_items for this response request.
      Input items and output items from this response are automatically added
      to this conversation after this response completes.

    --image=JSON
      Pass --image '{"context_compression":"enabled"}' or set
      --image.context-compression to auto, enabled, or disabled. Can be used
      more than once.

    --include=VALUE
      Specify additional output data to include in the model response.
      Currently supported values are:
      - web_search_call.action.sources: Include the sources of the web search
        tool call.
      - code_interpreter_call.outputs: Includes the outputs of python code
        execution in code interpreter tool call items.
      - computer_call_output.output.image_url: Include image urls from the
        computer call output.
      - file_search_call.results: Include the search results of the file search
        tool call.
      - message.input_image.image_url: Include image urls from the input
        message.
      - message.output_text.logprobs: Include logprobs with assistant messages.
      - reasoning.encrypted_content: Includes an encrypted version of reasoning
        tokens in reasoning item outputs. This enables reasoning items to be
        used in multi-turn conversations when using the Responses API
        statelessly (like when the store parameter is set to false, or when an
        organization is enrolled in the zero data retention program).

    --input=VALUE
      Text is literal by default. For JSON or YAML, use --input-structured.

      Text, image, file, audio, or video inputs used to generate a response.
      Audio parts are accepted only in a user message's content array. For each
      input_audio part, supply exactly one of audio_url (a base64 data URL) or
      file_id (an uploaded audio file). Remote audio URLs are not supported.
      For video, set the same execution on video_read and each new
      input_video_reference. Use file_id for server execution or video_id for
      client execution.

    --instructions=TEXT
      Text is literal by default. For JSON or YAML, use
      --instructions-structured.

      A system (or developer) message inserted into the model's context.

      When using along with previous_response_id, the instructions from a
      previous response will not be carried over to the next response. This
      makes it simple to swap out system (or developer) messages in new
      responses.

    --max-output-tokens=INTEGER
      An upper bound for the number of tokens that can be generated for a
      response, including visible output tokens and reasoning tokens
      (https://developers.openai.com/api/docs/guides/reasoning).

    --max-tool-calls=INTEGER
      The maximum number of total calls to built-in tools that can be processed
      in a response. This maximum number applies across all built-in tool
      calls, not per individual tool. Any further attempts to call a tool by
      the model will be ignored.

    --metadata=TEXT=VALUE
      Set of 16 key-value pairs that can be attached to an object. This can be
      useful for storing additional information about the object in a
      structured format.

      Keys are strings with a maximum length of 64 characters. Values are
      strings with a maximum length of 512 characters.

      Can be used more than once.
      Default: {}

    --model=MODEL
      Model ID. Fresh requests with input default to gpt-6.2-sol on global, US,
      and EU OpenAI endpoints. Use --model to choose another model.

    --moderation=TEXT=VALUE
      Configuration for running moderation on the input and output of this
      response.

      Can be used more than once.
      Default: {}

    --parallel-tool-calls=BOOLEAN
      Whether to allow the model to run tool calls in parallel.
      Default: true

    --previous-response-id=TEXT
      Text is literal by default. For JSON or YAML, use
      --previous-response-id-structured.

      The unique ID of the previous response to the model. Use this to create
      multi-turn conversations. Learn more about conversation state
      (https://developers.openai.com/api/docs/guides/conversation-state).
      Cannot be used in conjunction with conversation.

    --prompt-cache-key=TEXT
      Used by OpenAI to cache responses for similar requests to optimize your
      cache hit rates. Replaces the user field. Learn more
      (https://developers.openai.com/api/docs/guides/prompt-caching).

    --prompt-cache-options=TEXT=VALUE
      Options for prompt caching. Supported for gpt-5.6 and later models. By
      default, OpenAI automatically chooses one implicit cache breakpoint. You
      can add explicit breakpoints to content blocks with
      prompt_cache_breakpoint. Each request can write up to four breakpoints.
      For cache matching, OpenAI considers up to the latest 80 breakpoints in
      the conversation, without a content-block lookback limit. Set mode to
      explicit to disable the implicit breakpoint. The ttl defaults to 30m.
      Supported lifetimes depend on the API. See the prompt caching guide
      (https://developers.openai.com/api/docs/guides/prompt-caching) for
      current details. Can be used more than once.
      Default: {}

    --prompt-cache-retention=TEXT
      Deprecated. Use prompt_cache_options.ttl instead.

      The retention policy for the prompt cache. Set to 24h to enable extended
      prompt caching, which keeps cached prefixes active for longer, up to a
      maximum of 24 hours. Learn more
      (https://developers.openai.com/api/docs/guides/prompt-caching#prompt-cache-retention).
      This field expresses a maximum retention policy, while
      prompt_cache_options.ttl expresses a minimum cache lifetime. The two
      fields are independent and do not interact. For gpt-5.5, gpt-5.5-pro, and
      future models, only 24h is supported.

      For older models that support both in_memory and 24h, the default depends
      on your organization's data retention policy:
        - Organizations without ZDR enabled default to 24h.
        - Organizations with ZDR enabled default to in_memory when
          prompt_cache_retention is not specified.

    --reasoning=TEXT=VALUE
      Configuration options for reasoning models
      (https://developers.openai.com/api/docs/guides/reasoning).

      Can be used more than once.
      Default: {}

    --safety-identifier=TEXT
      A stable identifier used to help detect users of your application that
      may be violating OpenAI's usage policies. The IDs should be a string that
      uniquely identifies each user, with a maximum length of 128 characters.
      We recommend hashing their username or email address, in order to avoid
      sending us any identifying information. Learn more
      (https://developers.openai.com/api/docs/guides/safety-best-practices#implement-safety-identifiers).

    --service-tier=TEXT
      Specifies the processing type used for serving the request.
        - If set to 'auto', then the request will be processed with the service
          tier configured in the Project settings. Unless otherwise configured,
          the Project will use 'default'.
        - If set to 'default', then the request will be processed with the
          standard pricing and performance for the selected model.
        - If set to 'flex'
          (https://developers.openai.com/api/docs/guides/flex-processing), then
          the request will be processed with the Flex Processing service tier.
        - To opt-in to Fast mode
          (https://developers.openai.com/api/docs/guides/fast-mode) at the
          request level, include the service_tier=fast or service_tier=priority
          parameter for Responses or Chat Completions. The response will show
          service_tier=priority regardless of if you specify service_tier=fast
          or priority in your request.
        - If set to 'ultrafast', then the request will be processed with the
          access-controlled Ultrafast Processing service tier. This tier is
          currently available for gpt-5.6-sol; a response served through it
          will show service_tier=ultrafast.
        - When not set, the default behavior is 'auto'.

        When the service_tier parameter is set, the response body will include
        the service_tier value based on the processing mode actually used to
        serve the request. This response value may be different from the value
        set in the parameter.
      Default: auto

    --store=BOOLEAN
      Whether to store the generated model response for later retrieval via
      API. Defaults to true when omitted. If set to true, response data will be
      stored for at least 30 days, subject to the data retention exceptions
      (https://developers.openai.com/api/docs/guides/your-data#v1responses).
      Default: true

    --stream=BOOLEAN
      If set to true, the model response data will be streamed to the client as
      it is generated using server-sent events
      (https://developer.mozilla.org/en-US/docs/Web/API/Server-sent_events/Using_server-sent_events#Event_stream_format).
      See the Streaming section below
      (https://developers.openai.com/api/reference/resources/responses/streaming-events)
      for more information.
      Default: false

    --stream-options=TEXT=VALUE
      Options for streaming responses. Only set this when you set stream: true.

      Can be used more than once.
      Default: {}

    --temperature=NUMBER
      What sampling temperature to use, between 0 and 2. Higher values like 0.8
      will make the output more random, while lower values like 0.2 will make
      it more focused and deterministic. We generally recommend altering this
      or top_p but not both.
      Default: 1

    --text=TEXT=VALUE
      Configuration options for a text response from the model. Can be plain
      text or structured JSON data. Learn more:
      - Text inputs and outputs
        (https://developers.openai.com/api/docs/guides/text)
      - Structured Outputs
        (https://developers.openai.com/api/docs/guides/structured-outputs)

      Can be used more than once.
      Default: {}

    --tool-choice=VALUE
      How the model should select which tool (or tools) to use when generating
      a response. See the tools parameter to see how to specify which tools the
      model can call.

    --tool=VALUE
      An array of tools the model may call while generating a response. You can
      specify which tool to use by setting the tool_choice parameter.

      We support the following categories of tools:
      - Built-in tools: Tools that are provided by OpenAI that extend the
        model's capabilities, like web search
        (https://developers.openai.com/api/docs/guides/tools-web-search) or
        file search
        (https://developers.openai.com/api/docs/guides/tools-file-search).
        Learn more about built-in tools
        (https://developers.openai.com/api/docs/guides/tools).
      - MCP Tools: Integrations with third-party systems via custom MCP servers
        or predefined connectors such as Google Drive and SharePoint. Learn
        more about MCP Tools
        (https://developers.openai.com/api/docs/guides/tools-connectors-mcp).
      - Function calls (custom tools): Functions that are defined by you,
        enabling the model to call your own code with strongly typed arguments
        and outputs. Learn more about function calling
        (https://developers.openai.com/api/docs/guides/function-calling). You
        can also use custom tools to call your own code.

      Can be used more than once.

    --top-logprobs=INTEGER
      An integer between 0 and 20 specifying the maximum number of most likely
      tokens to return at each token position, each with an associated log
      probability. In some cases, the number of returned tokens may be fewer
      than requested.

    --top-p=NUMBER
      An alternative to sampling with temperature, called nucleus sampling,
      where the model considers the results of the tokens with top_p
      probability mass. So 0.1 means only the tokens comprising the top 10%
      probability mass are considered.

      We generally recommend altering this or temperature but not both.
      Default: 1

    --truncation=TEXT
      The truncation strategy to use for the model response.
      - auto: If the input to this Response exceeds the model's context window
        size, the model will truncate the response to fit the context window by
        dropping items from the beginning of the conversation.
      - disabled (default): If the input size will exceed the context window
        size for a model, the request will fail with a 400 error.
      Default: disabled

    --user=TEXT
      This field is being replaced by safety_identifier and prompt_cache_key.
      Use prompt_cache_key instead to maintain caching optimizations. A stable
      identifier for your end-users. Used to boost cache hit rates by better
      bucketing similar requests and  to help OpenAI detect and prevent abuse.
      Learn more
      (https://developers.openai.com/api/docs/guides/safety-best-practices#implement-safety-identifiers).

    --max-items=INTEGER
      Maximum items to return; omit or use -1 for unlimited, or use 0 for no
      items.
      Default: unlimited

    --answer-only
      Write only the answer text to stdout, including when streaming. Use > to
      save it.
      Default: false

    --image-output-dir=TEXT
      Save completed image tool results to an existing DIRECTORY. Preserve
      normal response output.

    --request-file=PATH|-
      Read a JSON or YAML request from a file, or use - for piped input.

    --conversation-structured=TEXT
      Set --conversation from JSON or YAML, including @file or @-.

    --input-structured=TEXT
      Set --input from JSON or YAML, including @file or @-.

    --instructions-structured=TEXT
      Set --instructions from JSON or YAML, including @file or @-.

    --previous-response-id-structured=TEXT
      Set --previous-response-id from JSON or YAML, including @file or @-.

    --help, -h
      show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Key setup: openai help setup
```
---
command
```
openai help --all responses ask
```
reponse
```
NAME
  openai responses ask - Ask a question or give instructions for piped text

SYNOPSIS
  openai responses ask PROMPT [FLAGS]

  Pass one quoted prompt. With piped text, the prompt becomes instructions. The
  CLI prints only the answer by default.

EXAMPLES
    $ openai responses ask "What is a vector store?"

FLAGS
    --max-output-tokens=INTEGER
      An upper bound for the number of tokens that can be generated for a
      response, including visible output tokens and reasoning tokens
      (https://developers.openai.com/api/docs/guides/reasoning).

    --model=MODEL
      Model ID. Fresh requests with input default to gpt-6.2-sol on global, US,
      and EU OpenAI endpoints. Use --model to choose another model.

    --store=BOOLEAN
      Whether to store the generated model response for later retrieval via
      API. Defaults to true when omitted. If set to true, response data will be
      stored for at least 30 days, subject to the data retention exceptions
      (https://developers.openai.com/api/docs/guides/your-data#v1responses).
      Default: true

    --stream=BOOLEAN
      If set to true, the model response data will be streamed to the client as
      it is generated using server-sent events
      (https://developer.mozilla.org/en-US/docs/Web/API/Server-sent_events/Using_server-sent_events#Event_stream_format).
      See the Streaming section below
      (https://developers.openai.com/api/reference/resources/responses/streaming-events)
      for more information.
      Default: false

    --answer-only
      Write only the answer text to stdout, including when streaming. Use > to
      save it.
      Default: false

    --help, -h
      show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Key setup: openai help setup
```
---
command
```
openai help --all responses delete
```
response
```
NAME
  openai responses delete - Deletes a model response with the given ID

SYNOPSIS
  openai responses delete [RESPONSE_ID | --response-id=RESPONSE_ID] [--help]
    [GLOBAL FLAG ...]

  Required request inputs: --response-id. Supply them through flags or piped
  JSON/YAML. The shown positional arguments can replace their matching flags.
  JSON/YAML keys: response_id.

FLAGS
  Required inputs
    --response-id=RESPONSE_ID
      ID of the response.

  Other options
    --help, -h
      show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Key setup: openai help setup
```
---
command
```
openai help --all responses cancel
```
response
```
NAME
  openai responses cancel - Cancels a model response with the given ID

SYNOPSIS
  openai responses cancel [RESPONSE_ID | --response-id=RESPONSE_ID] [--help]
    [GLOBAL FLAG ...]

  Required request inputs: --response-id. Supply them through flags or piped
  JSON/YAML. The shown positional arguments can replace their matching flags.
  JSON/YAML keys: response_id.

DESCRIPTION
  Only responses created with the background parameter set to true can be
  cancelled. Learn more
  (https://developers.openai.com/api/docs/guides/background).

FLAGS
  Required inputs
    --response-id=RESPONSE_ID
      ID of the response.

  Other options
    --help, -h
      show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Key setup: openai help setup
```
---
## Decisions API

command
```
openai help --all decisions
```
response
```
NAME
  openai decisions - Classify or score text and image inputs with structured
  questions

SYNOPSIS
  openai decisions COMMAND [--help] [GLOBAL FLAG ...]

ACTIONS
  create                  Use this endpoint to quickly answer classification or scoring questions
                          about some input.

FLAGS
  --help, -h              show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Command help: openai decisions COMMAND --help
  Key setup: openai help setup
```
---
command
```
openai help --all decisions create
```
response
```
NAME
  openai decisions create - Use this endpoint to quickly answer classification
  or scoring questions about some input

SYNOPSIS
  openai decisions create [--input=VALUE] [--model=MODEL] [--question=VALUE]...
    [FLAGS]

  Required request inputs: --input, --model, --question. Supply them through
  flags or piped JSON/YAML. JSON/YAML keys: input, model, questions.

DESCRIPTION
  You can ask multiple questions in one request.

FLAGS
  Required inputs
    --input=VALUE
      Text is literal by default. For JSON or YAML, use --input-structured.

      The input to evaluate for every question. Provide a text string or an
      ordered array of messages.

    --model=MODEL
      The model to use. Only gpt-6-luna is supported.

    --question=VALUE
      Ask 1–400 questions about the input. Each question can be a predicate,
      choice, or score. Answers come back in the same order. Can be used more
      than once.

  Other options
    --prompt-cache-key=TEXT
      Partition prompt cache reuse by caller-provided key.

    --prompt-cache-options=TEXT=VALUE
      Options for prompt caching. Supported for gpt-5.6 and later models. By
      default, OpenAI automatically chooses one implicit cache breakpoint. You
      can add explicit breakpoints to content blocks with
      prompt_cache_breakpoint. Each request can write up to four breakpoints.
      For cache matching, OpenAI considers up to the latest 80 breakpoints in
      the conversation, without a content-block lookback limit. Set mode to
      explicit to disable the implicit breakpoint. The ttl defaults to 30m,
      which is currently the only supported value. See the prompt caching guide
      (https://developers.openai.com/api/docs/guides/prompt-caching) for
      current details. Can be used more than once.
      Default: {}

    --safety-identifier=TEXT
      Opaque caller-provided end-user identifier, scoped by the verified org.
      Match Responses' limit; this is never the authenticated user identity.

    --input-structured=TEXT
      Set --input from JSON or YAML, including @file or @-.

    --help, -h
      show help

GLOBAL FLAGS
  --debug, --base-url, --format, --format-error, --transform,
  --transform-error, --raw-output, -r, --api-key, --admin-api-key,
  --organization, --project, --webhook-secret, --debug-body, --debug-sse,
  --debug-event-timing, --debug-max-bytes, --debug-max-events, --profile,
  --quiet, --verbose, --mtls-client-cert-file, --mtls-client-key-file,
  --header, -H

  Run $ openai --help for details.

NOTES
  Key setup: openai help setup
```