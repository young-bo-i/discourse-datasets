# frozen_string_literal: true

module ::DiscourseDatasets
  class Engine < ::Rails::Engine
    engine_name PLUGIN_NAME
    isolate_namespace DiscourseDatasets
  end
end
