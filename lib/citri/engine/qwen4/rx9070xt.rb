# Qwen4-35B-A3B on a Radeon RX 9070 XT (RDNA4, 16 GB) through Vulkan.
#
# This engine is the RX 7900 XTX engine with what a 16 GB RDNA4 card needs:
#
# * the RDNA4 cooperative-matrix fragment layout (shaders/wmma_layout.glsl,
#   selected in src/compute.c from the device name),
# * a 4-bit attention cache, which lets the full 262,144-token window, the
#   DFlash2 drafter and image input share 16 GB,
# * a 2,048-row prompt batch with the routed IQ experts on the matrix cores
#   from 1,024 rows, which reads prompts faster in less memory on this card,
# * a cap on reasoning tokens (reasoning_budget_tokens), for agents that
#   must answer within a fixed time.
#
# The parts live in rx7900xtx/ so that merges from the upstream engine stay
# small; only the settings and the request handling below differ.
ENV['CITRI_PREFILL_BATCH'] ||= '2048'
ENV['CITRI_WIDE_WMMA_BATCH'] ||= '1024'
ENV['CITRI_KV'] ||= 'q4'
require 'delegate'
require_relative 'rx7900xtx'

class Citri::Engine::Qwen4::RX9070XT < Citri::Engine::Qwen4::RX7900XTX
  # Appended when the reasoning budget runs out; generation then continues
  # from the cached prefix and answers.
  BUDGET_WRAP = "\n\nConsidering the limited time, I have to give the answer based on the thinking so far now.\n</think>\n\n"

  def self.valid_options
    options = super.dup
    options['--gpu INDEX'] = 'Vulkan GPU index (default: an RX 9070 XT, else another RDNA4 or RDNA3 Radeon)'
    options.merge(
      '--kv-cache FORMAT' => "Attention cache format: #{KV_FORMATS.keys.join(', ')} (default q4, which fits 262144 tokens in 16 GB)",
      '--reasoning-budget N' => 'Cap on reasoning tokens per request; a request\'s reasoning_budget_tokens overrides it (default none)'
    )
  end

  def initialize(kv_cache: nil, reasoning_budget: nil, **options)
    if kv_cache
      raise ArgumentError, "kv-cache must be one of #{KV_FORMATS.keys.join(', ')}" unless KV_FORMATS.key?(kv_cache.to_s)
      ENV['CITRI_KV'] = kv_cache.to_s
    end
    @reasoning_budget = budget_value(reasoning_budget)
    super(**options)
  end

  def prepare(request)
    prepared = super
    data = request.data
    budget = data.fetch('reasoning_budget_tokens') { data.fetch('thinking_budget', @reasoning_budget) }
    (@budgets ||= {}.compare_by_identity)[prepared] = budget_value(budget)
    prepared
  end

  # Runs the upstream completion. If the reasoning reaches its budget, closes
  # the thought and runs it again from the cached prefix for the answer.
  def complete(prepared, request, limit, timings, &emit)
    budget = (@budgets ||= {}.compare_by_identity).delete(prepared)
    return super unless budget && prepared.thinking
    thought = +''
    result = catch(:reasoning_budget) do
      next super(prepared, request, limit, timings) do |field, value|
        emit.call(field, value)
        next unless field == :reasoning_content
        thought << value
        throw :reasoning_budget, nil if timings.predicted_n >= budget
      end
    end
    return result if result
    spent = timings.predicted_n
    first = %i[@prompt_n @cache_n @start @excluded_prompt @decode_start].to_h { |name| [name, timings.instance_variable_get(name)] }
    wrap = Vocab.tokens(@vocab, BUDGET_WRAP)
    rest = limit - spent - wrap.size
    return ['length', @cache.cached_tokens] unless rest.positive?
    ids = prepared.ids + Vocab.tokens(@vocab, thought) + wrap
    answer = Prepared.new(ids, prepared.sampling, prepared.conversation, false, prepared.images)
    reason, = super(answer, Reusing.new(request), rest, timings, &emit)
    # The second run restarted the timings. Report the request's own prompt,
    # and both runs' output over both runs' time.
    timings.instance_variable_set(:@predicted_n, timings.predicted_n + spent + wrap.size)
    first.each { |name, value| timings.instance_variable_set(name, value) unless value.nil? }
    [reason, @cache.cached_tokens]
  end

  # The answer run always continues from the reasoning already in the cache.
  class Reusing < SimpleDelegator
    def reuse = true
  end

  private

  def budget_value(value)
    return nil if value.nil?
    n = value.is_a?(Integer) ? value : Integer(value, 10)
    raise ArgumentError, 'reasoning budget must be a nonnegative integer' if n.negative?
    n
  rescue TypeError, ArgumentError
    raise ArgumentError, 'reasoning budget must be a nonnegative integer'
  end
end
