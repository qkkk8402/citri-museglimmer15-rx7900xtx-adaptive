module AdaptiveEngineOptions
  def self.fixed_verification?(env = ENV)
    env['MODE'] == 'fixed' || env['CITRI_TREE_LIMIT8'] == '1'
  end

  def self.blocking_wait?(env = ENV)
    env['CITRI_XTX_POLL'] == '0'
  end

  def self.sampling(sampler)
    fields = %i[temperature reasoning_temperature top_k top_p min_p presence_penalty repetition_penalty]
    fields.to_h { |field| [field, sampler.public_send(field)] }.compact
  end

  # The launcher exports the resolved values from the patch registry.
  def self.snapshot(cvec_enabled:, env: ENV)
    opt_in = env.fetch('CITRI_OPT_IN_STATUS', '').split.to_h do |entry|
      name, value = entry.split('=', 2)
      [name, value == '1']
    end
    {
      opt_in: opt_in.freeze,
      cvec: cvec_enabled,
      verification_mode: fixed_verification?(env) ? 'fixed8' : 'adaptive',
      verify_rows: env['CITRI_MUSE_VERIFY_ROWS'] != '0',
      gpu_wait: blocking_wait?(env) ? 'blocking' : 'auto',
    }.freeze
  end
end
