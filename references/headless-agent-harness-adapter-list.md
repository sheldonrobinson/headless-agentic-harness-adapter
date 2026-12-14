# Headless Agent Harness Adapter
## Claude Code (Anthropic)
Name: claude-code
provider: anthropic
api-key: ANTHROPIC_API_KEY
Documentation: https://platform.claude.com/docs
Models:
 - claude-fable-5-2, capable, non-free
 - claude-sonnet-5-5. efficient, non-free
 - claude-haiku-5-5, lightweight, non-free
### Agent Harness
CLI: claude
Source: https://github.com/anthropics/claude-code
Documentation: https://code.claude.com/docs
### REST API
URL: https://api.anthropic.com
CLI: ant
api-family: Messages
Source: https://github.com/anthropics/anthropic-cli
Documentation: https://platform.claude.com/docs/en/api
### Decisions API
Provider: TypeSafe
CLI: jev-cli
api-key: TYPESAFE_API_KEY
URL: https://api.typesafe.ai/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://docs.typesafe.ai/api/system-one
Models: jev-latest, non-free

## Codex CLI / ChatGPT Work (OpenAI)
Name: codex
provider: openai
api-key: OPENAI_API_KEY
Documentation: hhttps://developers.openai.com/
Models:
 - gpt-6.2-astra, capable, non-free
 - gpt-6.2-sol. efficient, non-free
 - gpt-6-luna, lightweight, non-free
### Agent Harness
CLI: codex
Source: https://github.com/openai/codex
Documentation: https://learn.chatgpt.com/docs
### REST API
URL: https://api.openai.com/
CLI: openai
api-family: Responses
Source: https://github.com/openai/openai-cli
Documentation: https://developers.openai.com/api/docs/libraries/openai-cli
### Decisions API
Provider: OpenAI
CLI: openai
api-key: OPENAI_API_KEY
URL: https://api.openai.com/v1/decisions
Source: https://github.com/openai/openai-cli
Documentation: https://developers.openai.com/api/reference/resources/decisions
Models: gpt-6-luna, non-free

## Antigravity (Google)
Name: antigravity
provider: google
api-key: GEMINI_API_KEY
Documentation: https://aistudio.google.com/docs
Models:
 - gemini-4-carbon, capable, non-free
 - gemini-4-neon, efficient, non-free
 - gemini-4-hydrogen, lightweight, non-free
### Agent Harness
CLI: agy
Source: https://github.com/google-antigravity/antigravity-cli
Documentation:https://antigravity.google/docs
### REST API
URL: https://generativelanguage.googleapis.com/v1beta
CLI: gemini-api
api-family: Interactions
Source: https://github.com/google-gemini/gemini-api-cli
Documentation: https://aistudio.google.com/docs
### Decisions API
Provider: Google
CLI: gemini-api
decisions-api-family: decisions
api-key: GEMINI_API_KEY
URL: https://generativelanguage.googleapis.com/v1beta/decisions
Source: https://github.com/google-gemini/gemini-api-cli
Documentation:
  - https://aistudio.google.com/docs/decisions-api
  - https://developers.openai.com/api/reference/cli/resources/decisions
Models: gemini-decision-1, non-free

# GitHub Copilot (Microsoft)
Name: copilot
provider: microsoft
api-key: COPILOT_GITHUB_TOKEN
Documentation:
  - https://docs.github.com/en/copilot
  - https://github.com/features/copilot
Models:
 - mai-code-2, capable, non-free
 - mai-code-2-flash, efficient, non-free
 - mai-code-1.1-flash, fast, non-free
### Agent Harness
CLI: copilot
Source: https://github.com/github/copilot-cli
Documentation: https://docs.github.com/en/copilot/how-tos/copilot-cli
### REST API
URL: http://api.individual.githubcopilot.com
CLI: copilot
api-family: Response
Source: https://github.com/github/copilot-cli
Documentation:
  - https://docs.github.com/en/copilot/reference/copilot-cli-reference
  - https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/endpoints
### Decisions API
Provider: Microsoft
CLI: copilot
CLI (alternate): openai
decisions-api-family: decisions
api-key: COPILOT_GITHUB_TOKEN
URL: http://api.individual.githubcopilot.com/v1/decisions
Source:
  - https://github.com/github/copilot-cli
  - https://github.com/openai/openai-cli
Documentation:
  - https://learn.microsoft.com/en-us/azure/foundry/foundry-models/how-to/use-foundry-models-microsoft-decision
  - https://developers.openai.com/api/reference/cli/resources/decisions
Models: microsoft-decision-1.1, non-free, remote

# OpenCode
Name: opencode
provider: opencode
api-key: OPENCODE_API_KEY
Documentation: https://opencode.ai/docs/
Models:
 - qwen4-max-free, capable, free
 - mimo-v2.6-flash-free, efficient, free
 - hy4-flash-free,fast, free
### Agent Harness
CLI: opencode
Source: https://github.com/anomalyco/opencode
Documentation: https://opencode.ai/docs/cli/
### REST API
URL: https://opencode.ai/inference
CLI: opencode
api-family: Inference
Source: https://github.com/anomalyco/opencode
Documentation:
  - https://opencode.ai/docs/api
  - https://opencode.ai/docs/console/api/
  - https://opencode.ai/docs/console/api/inference
### Decisions API
Provider: Opencode
CLI: opencode
CLI (alternate): jev-cli
decisions-api-family: systemone
api-key: OPENCODE_API_KEY
URL: https://opencode.ai/inference/systemone/v1/systemone
Source:
  - https://github.com/anomalyco/opencode
  - https://github.com/shaharia-lab/jev-cli
Documentation: https://opencode.ai/docs/api#tag-generate
Models: jev-1.13-free, free, remote

# oh-my-pi
Name: oh-my-pi
provider: openrouter
api-key: OPENROUTER_API_KEY
Documentation:
  - https://omp.sh/docs
  - https://openrouter.ai/docs/
Models:
 - meta/muse-ember-1.1:free, capable, free
 - recursive/flint-v1.1:free, efficient, free
 - liquid/lfm-3-1.7b:free, fast, free
### Agent Harness
CLI: omp
Source: https://github.com/can1357/oh-my-pi
Documentation: https://omp.sh/docs/cli
### REST API
URL: https://openrouter.ai/api/
CLI: omp
api-family: Response
Source: https://github.com/can1357/oh-my-pi
Documentation:
  - https://openrouter.ai/docs/
### Decisions API
Provider: Openrouter
CLI: curl
decisions-api-family: systemone
api-key: OPENROUTER_API_KEY
URL: https://openrouter.ai/api/alpha/decisions
Source: https://github.com/openai/openai-cli
Documentation:
  - https://openrouter.ai/docs/guides/features/decisions
  - https://openrouter.ai/perplexity/pplx-decider-v1.3:free?view=api
  - https://developers.openai.com/api/reference/cli/resources/decisions
Models: perplexity/pplx-decider-v1.3:free, free, remote

# Codewhale
name: codewhale
provider: nvidia
api-key: NVIDIA_API_KEY
Documentation:
  - https://codewhale.net/en/docs
  - https://build.nvidia.com/
Models:
 - stepfun-ai/step-5-preview, capable, free
 - minimaxai/minimax-m3.1-flash, efficient, free
 - poolside/laguna-xs-2.1, fast,free
### Agent Harness
CLI: codewhale
Source: https://github.com/codewhale-hq/Codewhale
Documentation: https://codewhale.net/en/docs
### REST API
URL: https://integrate.api.nvidia.com/v1
CLI: codewhale
api-family: Completions
Source: https://github.com/codewhale-hq/Codewhale
Documentation:
  - https://build.nvidia.com/stepfun-ai/step-5-preview/apireference
  - https://build.nvidia.com/minimaxai/minimax-m3.1-flash/apireference
  - https://build.nvidia.com/poolside/laguna-xs-2.1/apireference
### Decisions API
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation:
  - https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
  - https://docs.typesafe.ai/api/system-one
Models: perplexity-ai/pplx-decider-v1.3, free, remote

# Codewhale with Bifrost
name: codewhale
provider: bifrost
api-key: BIFROST_TOKEN
Documentation:
  - https://codewhale.net/en/docs
  - https://docs.getbifrost.ai/
  - https://build.nvidia.com/
Models:
 - nvidia/moonshotai/kimi-k3.1-pro, capable, free
 - nvidia/z-ai/glm-5.3-flash, efficient, free
 - nvidia/poolside/laguna-xs-2.1, fast,free
### Agent Harness
CLI: codewhale
Source: https://github.com/codewhale-hq/Codewhale
Documentation: https://codewhale.net/en/docs
### REST API
URL: https://integrate.api.nvidia.com/v1
CLI: codewhale
api-family: Completions
Source: https://github.com/codewhale-hq/Codewhale
Documentation:
  - https://build.nvidia.com/moonshotai/kimi-k3_1-pro/apireference
  - https://build.nvidia.com/z-ai/glm-5-3-flash/apireference
  - https://build.nvidia.com/poolside/laguna-xs-2.1/apireference
### Decisions API
Provider: llamacpp
CLI: codewhale
CLI (alternate): jev-cli
decisions-api-family: systemone
api-key: "default"
URL: http://${LLAMA_HOST}:${LLAMA_PORT}/v1/systemone
Source:
  - https://github.com/codewhale-hq/Codewhale
  - https://github.com/shaharia-lab/jev-cli
Documentation:
  - https://github.com/ggml-org/llama.cpp/tree/master/tools/server#openai-compatible-api-endpoints
  - https://docs.typesafe.ai/api/system-one
Models: LiquidAI/d1-Omni-2B-GGUF:Q8_0, free, local

# Goose (Block)
name Goose
provider: nvidia
api-key: NVIDIA_API_KEY
Documentation:
  - https://goose-docs.ai/docs
  - https://build.nvidia.com/
Models:
 - nvidia/nemotron-3-ultra-550b-a55b, capable, free
 - nvidia/nemotron-3.5-super-vl-120b-a12b, efficient
 - nvidia/nemotron-3.5-lightning-30b-a3b, fast, free
### Agent Harness
CLI: codewhale
Source: https://github.com/aaif-goose/goose
Documentation: https://goose-docs.ai/docs/guides/goose-cli-commands
### REST API
URL: https://integrate.api.nvidia.com/v1
CLI: goose
api-family: Completions
Source: https://github.com/aaif-goose/goose
Documentation:
  - https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b/apireference
  - https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b/apireference
  - https://build.nvidia.com/nvidia/nemotron-3.5-lightning-30b-a3b/apireference
### Decisions API
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation:
  - https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
  - https://docs.typesafe.ai/api/system-one
Models: perplexity-ai/pplx-decider-v1.3, free, remote

# Goose (Block) with Bifrost
name Goose
provider: bifrost
api-key: BIFROST_TOKEN
Documentation:
  - https://goose-docs.ai/docs
  - https://docs.getbifrost.ai/
  - https://build.nvidia.com/
Models:
 - nvidia/thinkingmachines/inkling-2-small, capable, free
 - nvidia/nvidia/nemotron-3.5-super-vl-120b-a12b, efficient, free
 - nvidia/thinkingmachines/inkling-2-mini, fast, free
### Agent Harness
CLI: codewhale
Source: https://github.com/aaif-goose/goose
Documentation: https://goose-docs.ai/docs/guides/goose-cli-commands
### REST API
URL: https://integrate.api.nvidia.com/v1
CLI: goose
api-family: Completions
Source: https://github.com/aaif-goose/goose
Documentation:
  - https://build.nvidia.com/thinkingmachines/inkling-2-small/apireference
  - https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b/apireference
  - https://build.nvidia.com/thinkingmachines/inkling-2-mini/apireference
  - https://docs.getbifrost.ai/api
### Decisions API
Provider: llamacpp
CLI: goose
CLI (alternate): jev-cli
decisions-api-family: systemone
api-key: "default"
URL: http://${LLAMA_HOST}:${LLAMA_PORT}/v1/systemone
Source:
  - https://github.com/aaif-goose/goose
  - https://github.com/shaharia-lab/jev-cli
Documentation:
  - https://github.com/ggml-org/llama.cpp/tree/master/tools/server#openai-compatible-api-endpoints
  - https://docs.typesafe.ai/api/system-one
Models: LiquidAI/d1-Omni-2B-GGUF:Q8_0, free, local

# Other AI Providers
## Groq-Hosted
provider: bifrost OR groq
api-key: BIFROST_TOKEN OR GROQ_API_KEY
Documentation:
  - https://console.groq.com/docs/
Models:
 - when groq
     - openai/gpt-oss-120b, capable, free
     - qwen/qwen3.8-27b, efficient, free
     - openai/gpt-oss-20b, fast, free
 - when bifrost
     - groq/openai/gpt-oss-120b, capable, free
     - groq/qwen/qwen3.8-27b, efficient, free
     - groq/openai/gpt-oss-20b, fast, free
### REST API
URL: https://api.groq.com/openai/
api-family: Responses
Documentation: https://console.groq.com/docs/api-reference

## NaraRouter
provider: bifrost OR nararouter
api-key: BIFROST_TOKEN OR NARAROUTER_API_KEY
Documentation:
  - https://router.bynara.id/docs
Models:
 - when nararouter
     - glm-5.3-flash-free, capable, free
     - muse-ember-1.1-free, efficient, free
     - mistral-medium-free, fast, free
 - when bifrost
     - nararouter/glm-5.3-flash-free, capable, free
     - nararouter/muse-ember-1.1-free, efficient, free
     - nararouter/mistral-medium-free, fast, free
### REST API
URL: https://router.bynara.id/v1
api-family: Responses
Documentation: https://router.bynara.id/docs#endpoints

## OpenRouter
provider: bifrost OR openrouter
api-key: BIFROST_TOKEN OR OPENROUTER_API_KEY
Documentation:
  - https://docs.getbifrost.ai/
Models:
 - when openrouter
     - meta/muse-ember-1.1:free, capable, free
     - recursive/flint-v1.1:free, efficient, free
     - liquid/lfm-3-1.7b:free, fast, free
 - when bifrost
     - openrouter/meta/muse-ember-1.1:free, capable, free
     - openrouter/recursive/flint-v1.1:free, efficient, free
     - openrouter/liquid/lfm-3-1.7b:free, fast, free
### REST API
URL: https://openrouter.ai/api/
api-family: Response
Documentation: https://openrouter.ai/docs/
### Decisions API
Provider: Openrouter
CLI: curl
decisions-api-family: systemone
api-key: OPENROUTER_API_KEY
URL: https://openrouter.ai/api/alpha/decisions
Documentation:
  - https://openrouter.ai/docs/guides/features/decisions
  - https://developers.openai.com/api/reference/cli/resources/decisions
  - https://openrouter.ai/perplexity/pplx-decider-v1.3:free?view=api
Models: perplexity/pplx-decider-v1.3:free, free

## OpenRouter-NVIDIA
provider: bifrost OR openrouter
api-key: BIFROST_TOKEN OR OPENROUTER_API_KEY
Documentation:
  - https://docs.getbifrost.ai/
Models:
 - when openrouter
     - nvidia/nemotron-3-ultra-550b-a55b:free, capable, free
     - nvidia/nemotron-3.5-super-vl:free, efficient, free
     - nvidia/nemotron-3.5-lightning:free, fast, non-free
 - when bifrost
     - openrouter/nvidia/nemotron-3-ultra-550b-a55b:free, capable, free
     - openrouter/nvidia/nemotron-3.5-super-vl:free, efficient, free
     - openrouter/nvidia/nemotron-3.5-lightning:free, fast, non-free
### REST API
URL: https://openrouter.ai/api/
api-family: Responses
Documentation: https://openrouter.ai/docs/
### Decisions API
Provider: Openrouter
CLI: curl
decisions-api-family: systemone
api-key: OPENROUTER_API_KEY
URL: https://openrouter.ai/api/alpha/decisions
Source: https://github.com/openai/openai-cli
Documentation:
  - https://openrouter.ai/docs/guides/features/decisions
  - https://developers.openai.com/api/reference/cli/resources/decisions
  - https://openrouter.ai/perplexity/pplx-decider-v1.3:free
Models:
 - perplexity/pplx-decider-v1.3:free, free

## NVIDIA
provider: bifrost OR nvidia
api-key: BIFROST_TOKEN OR NVIDIA_API_KEY
Documentation:
  - https://docs.getbifrost.ai/
  - https://build.nvidia.com/
Models:
 - when nvidia
     - nvidia/nemotron-3-ultra-550b-a55b, capable, free
     - nvidia/nemotron-3.5-super-vl-120b-a12b, efficient, free
     - nvidia/nemotron-3.5-lightning-30b-a3b, fast, free
 - when bifrost
     - nvidia/nvidia/nemotron-3-ultra-550b-a55b, capable, free
     - nvidia/nvidia/nemotron-3.5-super-vl-120b-a12b, efficient, free
     - nvidia/nvidia/nemotron-3.5-lightning-30b-a3b, fast, free
### REST API
URL: https://integrate.api.nvidia.com/v1
api-family: Completions
Documentation:
  - https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b/apireference
  - https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b/apireference
  - https://build.nvidia.com/nvidia/nemotron-3.5-lightning-30b-a3b/apireference
### Decisions API
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
Models: perplexity-ai/pplx-decider-v1.3, ree

## Enterprise-Closed
provider: bifrost OR nvidia
api-key: BIFROST_TOKEN OR NVIDIA_API_KEY
alias: enterprise-closed
Documentation:
  - https://docs.getbifrost.ai/
  - https://build.nvidia.com/
Models:
 - when nvidia
     - thinkingmachines/inkling-2-small, capable, free
     - nvidia/nemotron-3.5-super-vl-120b-a12b, efficient, free
     - thinkingmachines/inkling-2-mini, fast, free
 - when bifrost
     - nvidia/thinkingmachines/inkling-2-small, capable, free
     - nvidia/nvidia/nemotron-3.5-super-vl-120b-a12b, efficient, free
     - nvidia/thinkingmachines/inkling-2-mini, fast, free  
### REST API
URL: https://integrate.api.nvidia.com/v1
api-family: Completions
Documentation:
  - https://build.nvidia.com/thinkingmachines/inkling-2-small/apireference
  - https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b/apireference
  - https://build.nvidia.com/thinkingmachines/inkling-2-mini/apireference
### Decisions API
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
Models: perplexity-ai/pplx-decider-v1.3, free

## Enterprise-Open
provider: bifrost OR nvidia
api-key: BIFROST_TOKEN OR NVIDIA_API_KEY
Documentation:
  - https://docs.getbifrost.ai/
  - https://build.nvidia.com/
Models:
 - when nvidia
     - moonshotai/kimi-k3.1-pro, capable, free
     - z-ai/glm-5.3-flash, efficient, free
     - poolside/laguna-xs-2.1, fast, free
 - when bifrost
     - nvidia/moonshotai/kimi-k3.1-pro, capable, free
     - nvidia/z-ai/glm-5.3-flash, efficient, free
     - nvidia/poolside/laguna-xs-2.1, fast, free
### REST API
URL: https://integrate.api.nvidia.com/v1
api-family: Completions
Documentation:
  - https://build.nvidia.com/moonshotai/kimi-k3_1-pro/apireference
  - https://build.nvidia.com/z-ai/glm-5-3-flash/apireference
  - https://build.nvidia.com/poolside/laguna-xs-2.1/apireference
### Decisions API
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
Models: perplexity-ai/pplx-decider-v1.3, free

## Professional-Open
provider: bifrost OR nvidia
api-key: BIFROST_TOKEN OR NVIDIA_API_KEY
Documentation:
  - https://docs.getbifrost.ai/
  - https://build.nvidia.com/
Models:
 - when nvidia
     - stepfun-ai/step-5-preview, capable, free
     - minimaxai/minimax-m3.1-flash, efficient, free
     - poolside/laguna-xs-2.1, fast, free
 - when bifrost
     - nvidia/stepfun-ai/step-5-preview, capable, free
     - nvidia/minimaxai/minimax-m3.1-flash, efficient, free
     - nvidia/poolside/laguna-xs-2.1, fast, free
### REST API
URL: https://integrate.api.nvidia.com/v1
api-family: Completions
Documentation:
  - https://build.nvidia.com/stepfun-ai/step-5-preview/apireference
  - https://build.nvidia.com/minimaxai/minimax-m3.1-flash/apireference
  - https://build.nvidia.com/poolside/laguna-xs-2.1/apireference
### Decisions API
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
Models: perplexity-ai/pplx-decider-v1.3, free

## OpenCode
provider: bifrost OR opencode
api-key: BIFROST_TOKEN OR OPENCODE_API_KEY
Documentation:
  - https://docs.getbifrost.ai/
  - https://opencode.ai/docs/
Models:
 - when opencode
     - qwen4-max-free, capable, free
     - mimo-v2.6-flash-free, efficient, free
     - hy4-flash-free,fast, free
 - when bifrost
     - opencode/qwen4-max-free, capable, free
     - opencode/mimo-v2.6-flash-free, efficient, free
     - opencode/hy4-flash-free,fast, free 
### REST API
URL: https://opencode.ai/inference
api-family: Inference
Documentation:
  - https://opencode.ai/docs/api
  - https://opencode.ai/docs/console/api/
  - https://opencode.ai/docs/console/api/inference
### Decisions API
Provider: opencode
CLI (alternate): jev-cli
decisions-api-family: systemone
api-key: OPENCODE_API_KEY
api-key (alternate): TYPESAFE_API_KEY=$OPENCODE_API_KEY
URL: https://opencode.ai/inference/systemone/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://opencode.ai/docs/api#tag-generate
Models:
 - jev-1.13-free, free

## Decision Providers
### AISense
Provider: AISense
CLI: curl
URL: https://aisenseapi.com/services/v1/decide
Documentation: https://aisense.no/free-public-api-decide-api-endpoint

### OpenRouter
Provider: Openrouter
CLI: curl
decisions-api-family: systemone
api-key: OPENROUTER_API_KEY
api-key (alternate): TYPESAFE_API_KEY=$OPENROUTER_API_KEY
URL: https://openrouter.ai/api/alpha/decisions
Source: https://github.com/openai/openai-cli
Documentation:
  - https://openrouter.ai/docs/guides/features/decisions
  - https://openrouter.ai/perplexity/pplx-decider-v1.3:free
  - https://openrouter.ai/antdigital/lingdt-decision-fast-1.0:free
Models:
 - perplexity/pplx-decider-v1.3:free, free
 - antdigital/lingdt-decision-fast-1.0:free, free

### NVIDIA
Provider: nvidia
CLI: jev-cli
decisions-api-family: systemone
api-key: NVIDIA_API_KEY
URL: https://integrate.api.nvidia.com/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation:
  - https://build.nvidia.com/perplexity-ai/pplx-decider-v1-3/apireference
  - https://docs.typesafe.ai/api/system-one
Models: perplexity-ai/pplx-decider-v1.3, free

### Opencode
Provider: Opencode
CLI (alternate):  jev-cli
decisions-api-family: systemone
api-key: OPENCODE_API_KEY
api-key (alternate): TYPESAFE_API_KEY=$OPENCODE_API_KEY
URL: https://opencode.ai/inference/systemone/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://opencode.ai/docs/api#tag-generate
Models:
 - jev-1.13-free, free

### Bifrost
Provider: Bifrost
CLI (alternate): jev-cli
decisions-api-family: systemone
api-key: BIFROST_TOKEN
URL: https://${BIFROST_HOST}:${BIFROST_PORT}/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://docs.getbifrost.ai/api-reference/decisions/evaluate-a-decision
Models: SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0, free, local

### LlaMaCpp
Provider: llamacpp
CLI (alternate): jev-cli
decisions-api-family: systemone
api-key: "default"
URL: http://${LLAMA_HOST}:${LLAMA_PORT}/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation:
  - https://github.com/ggml-org/llama.cpp/tree/master/tools/server#openai-compatible-api-endpoints
  - https://docs.typesafe.ai/api/system-one
Models: LiquidAI/d1-Omni-2B-GGUF:Q8_0, free, local

### Microsoft
Provider: Microsoft
CLI: copilot
CLI (alternate): openai
decisions-api-family: decisions
api-key: COPILOT_GITHUB_TOKEN
URL: http://api.individual.githubcopilot.com/v1/decisions
Source:  https://github.com/github/copilot-cli
Documentation: https://learn.microsoft.com/en-us/azure/foundry/foundry-models/how-to/use-foundry-models-microsoft-decision
Models:
 - microsoft-decision-1.1, non-free

### Google
Provider: Google
CLI: gemini-api
decisions-api-family: decisions
api-key: GEMINI_API_KEY
URL: https://generativelanguage.googleapis.com/v1beta/decisions
Source: https://github.com/google-gemini/gemini-api-cli
Documentation: https://aistudio.google.com/docs/decisions-api
Models:
 - gemini-decision-1, non-free

### OpenAI
Provider: OpenAI
CLI: openai
api-key: OPENAI_API_KEY
URL: https://api.openai.com/v1/decisions
Source: https://github.com/openai/openai-cli
Documentation: https://developers.openai.com/api/reference/resources/decisions
Models:
 - gpt-6-luna, non-free

### TypeSafe
Provider: TypeSafe
CLI: jev-cli
api-key: TYPESAFE_API_KEY
URL: https://api.typesafe.ai/v1/systemone
Source: https://github.com/shaharia-lab/jev-cli
Documentation: https://docs.typesafe.ai/api/system-one
Models:
 - jev-latest, non-free

---
## Compatibility Matrix

| Agent        |  List of Decision Providers                              | List of AI Providers                                                                                                            |
|:-------------|---------------------------------------------------------:|--------------------------------------------------------------------------------------------------------------------------------:|
| claude-code  | TypeSafe                                                 | anthropic                                                                                                                       |
| codex        | OpenAI                                                   | openai                                                                                                                          |
| copilot      | Microsoft                                                | microsoft                                                                                                                       |
| antigravity  | Google                                                   | google                                                                                                                          |
| oh-my-pi     | OpenRouter, OpenCode, AISense, Bifrost, NVIDIA, LlaMaCpp | groq-hosted, nararouter, openrouter, openrouter-nvidia, nvidia, enterprise-closed, enterprise-open, professional-open, opencode |
| opencode     | OpenRouter, OpenCode, AISense, Bifrost, NVIDIA, LlaMaCpp | groq-hosted, nararouter, openrouter, openrouter-nvidia, nvidia, enterprise-closed, enterprise-open, professional-open, opencode |
| codewhale    | OpenRouter, OpenCode, AISense, Bifrost, NVIDIA, LlaMaCpp | groq-hosted, nararouter, openrouter, openrouter-nvidia, nvidia, enterprise-closed, enterprise-open, professional-open, opencode |
| goose        | OpenRouter, OpenCode, AISense, Bifrost, NVIDIA, LlaMaCpp | groq-hosted, nararouter, openrouter, openrouter-nvidia, nvidia, enterprise-closed, enterprise-open, professional-open, opencode |
