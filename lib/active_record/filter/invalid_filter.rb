# frozen_string_literal: true

module ActiveRecord
  # Raised when a filter names an unknown column or association, or uses an
  # unsupported operator, value or type. Subclasses StatementInvalid so a
  # `rescue ActiveRecord::StatementInvalid` handler catches a bad filter the
  # same way it catches the SQL error the filter would otherwise produce,
  # while callers can rescue this narrower class to tell a bad filter
  # parameter apart from a genuine database error.
  class InvalidFilter < StatementInvalid
  end

  # Deprecated: use ActiveRecord::InvalidFilter. Removed in 11.0.
  deprecate_constant :UnkownFilterError, 'ActiveRecord::InvalidFilter',
    deprecator: ActiveRecord.deprecator
end
