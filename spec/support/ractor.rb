# frozen_string_literal: true

# Ruby 4 renamed Ractor#take to Ractor#value.
def ractor_value(ractor)
  Ractor.method_defined?(:value) ? ractor.value : ractor.take
end
