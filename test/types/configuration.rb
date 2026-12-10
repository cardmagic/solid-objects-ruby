# rbs_inline: enabled

class ConfigurationConsumer
  def allow_idle(configuration)
    configuration.allow_idle_supervisor = true
    nil
  end

  def idle_allowed(configuration)
    configuration.allow_idle_supervisor
  end
end
