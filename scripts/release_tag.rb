# frozen_string_literal: true

# Reads a release tag: v1.7.0-beta3 (tvOS), ios-v1.7.0-beta3, mac-v1.7.0-beta3.
module ReleaseTag
  PATTERN = /\A(?:ios-|mac-)?v(?<version>\d+\.\d+\.\d+)(?:-(?<kind>beta|rc)(?<number>\d+))?\z/

  module_function

  # "1.7.0", or nil without a (readable) tag.
  def version(tag)
    PATTERN.match(tag.to_s)&.[](:version)
  end

  # 3 for v1.7.0-beta3; nil for any other tag, or none.
  def beta(tag)
    match = PATTERN.match(tag.to_s)
    match[:number].to_i if match && match[:kind] == "beta"
  end
end
