# frozen_string_literal: true

# Loaded by parameters_spec: NoteIn is found through the namespace, as Ruby resolves any constant
# in a keyword class body.
module NamespacedFixture
  class NoteIn
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :text
  end

  class NoteOut
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :text
  end

  class NotesEndpoint
    include Adornment::API::Endpoint

    Post "/notes"
    Output NoteOut
    Params note: Body[NoteIn]
    def create(note:) = note
  end
end
