# frozen_string_literal: true

module DiscourseDatasets
  module NumberFormat
    SIZE_UNITS = %w[B KB MB GB TB PB].freeze

    def self.delimited(number)
      number.to_i.to_s.gsub(/\B(?=(\d{3})+(?!\d))/, ",") if !number.nil?
    end

    def self.size(bytes)
      return if bytes.nil?

      value = bytes.to_f
      unit = 0
      while value >= 1024 && unit < SIZE_UNITS.length - 1
        value /= 1024
        unit += 1
      end
      precision = unit.zero? || value >= 100 ? 0 : 1
      "#{format("%.#{precision}f", value)} #{SIZE_UNITS[unit]}"
    end
  end
end
