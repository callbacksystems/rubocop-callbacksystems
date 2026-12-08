# Active Record methods grouped by their effect and return value.
module RuboCop::Callbacksystems::Rails::ActiveRecordMethods
  SCOPE_MACRO = :scope
  CONNECTION_ACCESSORS = %i[ connection lease_connection ]
  CONNECTION_POOL_ACCESSOR = :connection_pool
  ADAPTER_POOL_ACCESSOR = :pool
  CONNECTION_POOL_CHECKOUT = :checkout
  NATIVE_CONNECTION_ACCESSOR = :raw_connection
  CONNECTION_TABLE_WRITES = %i[ insert_fixture insert_fixtures_set truncate truncate_tables ]
  CONNECTION_SQL_EXECUTION = %i[
    delete exec_delete exec_insert exec_insert_all exec_query exec_update execute execute_batch explain insert
    internal_exec_query internal_execute query raw_exec_query raw_execute select select_all select_one select_rows
    select_value select_values update
  ]
  NATIVE_SQL_EXECUTION = %i[
    async_exec exec exec_params exec_prepared prepare send_query send_query_params send_query_prepared
  ]

  SAVE_CALLBACK_EVENTS = %i[ save create update ]
  SAVE_CALLBACK_CHAINS = SAVE_CALLBACK_EVENTS.product(RuboCop::Callbacksystems::Rails::Callbacks::TIMINGS)
    .to_h { |event, timing| [ :"#{timing}_#{event}", [ event, timing ] ] }

  COMMIT_MACRO_ACTIONS = {
    after_save_commit: SAVE_CALLBACK_EVENTS.excluding(:save), after_create_commit: [ :create ],
    after_update_commit: [ :update ], after_destroy_commit: [ :destroy ]
  }
  COMMIT_CALLBACK_EVENTS = %i[ before_commit commit ]
  CALLBACK_CHAINS = {
    before_validation: [ :validation, :before ], after_validation: [ :validation, :after ],
    before_destroy: [ :destroy, :before ], before_commit: [ :before_commit, :before ], after_commit: [ :commit, :after ]
  }.merge(SAVE_CALLBACK_CHAINS).merge(COMMIT_MACRO_ACTIONS.transform_values { [ :commit, :after ] })

  CALLBACK_MACROS = CALLBACK_CHAINS.keys | %i[
    after_destroy after_find after_initialize after_rollback after_touch around_destroy
  ]

  AREL_METHODS = %i[
    arel arel_column arel_column_aliases_from_hash arel_column_with_table arel_columns arel_columns_from_hash
    arel_from_relation arel_table arel_visitor build_arel resolve_arel_attribute resolve_arel_attributes
  ]

  EAGER_LOADING_METHODS = %i[ preload eager_load includes ]
  FILTER_METHODS = %i[ where having ]
  JOIN_METHODS = %i[ joins left_joins left_outer_joins ]
  CTE_METHODS = %i[ with with_recursive ]
  BATCH_YIELD_KINDS = { find_each: :record, find_in_batches: :batch, in_batches: :relation }
  BATCH_METHODS = BATCH_YIELD_KINDS.keys
  BATCH_ENUMERATOR_YIELD_KINDS = { each: :relation, each_record: :record }
  BATCH_ITERATORS = BATCH_METHODS | BATCH_ENUMERATOR_YIELD_KINDS.keys

  RELATION_SELECTIONS = %i[ except only unscope ]
  RELATION_VALUE_KEYS = EAGER_LOADING_METHODS | %i[
    annotate create_with distinct extending from group having joins left_outer_joins limit lock offset
    optimizer_hints order readonly references reordering reverse_order select skip_query_cache strict_loading
    unscope where with
  ]
  RELATION_BUILDERS = %i[
    all and annotate create_with distinct excluding extending from group in_order_of invert_where limit lock
    merge none offset optimizer_hints or order readonly references regroup reorder reselect reverse_order rewhere
    select strict_loading unscoped without
  ] | EAGER_LOADING_METHODS | FILTER_METHODS | JOIN_METHODS | CTE_METHODS | RELATION_SELECTIONS

  CREATE_METHODS = %i[ create create! ]
  CONDITIONAL_CREATE_METHODS = %i[
    create_or_find_by create_or_find_by! find_or_create_by find_or_create_by! first_or_create first_or_create!
  ]
  SAVE_METHODS = %i[ save save! ]

  RECORD_LOOKUPS = %i[ find_by find_by! find_sole_by first! last! reload sole take! ]
  RECORD_CONSTRUCTORS = %i[ new build ]
  RECORD_BUILDERS = RECORD_CONSTRUCTORS | [ :find_or_initialize_by ] | CREATE_METHODS |
    CONDITIONAL_CREATE_METHODS | RECORD_LOOKUPS
  POSITIONAL_FINDERS = %i[
    find first last take second second! third third! fourth fourth! fifth fifth! forty_two forty_two!
    second_to_last second_to_last! third_to_last third_to_last!
  ]

  LOW_LEVEL_WRITES = %i[
    _delete_record _insert_record _update_record decrement! decrement_counter delete delete_all delete_by increment!
    increment_counter insert insert! insert_all insert_all! reset_counters toggle! touch_all update_all update_attribute
    update_attribute! update_column update_columns update_counters upsert upsert_all
  ]
  WRITES = LOW_LEVEL_WRITES | CREATE_METHODS | CONDITIONAL_CREATE_METHODS | SAVE_METHODS |
    %i[ destroy destroy! destroy_all destroy_by touch update update! ]
  BATCH_BLOCK_WRITES = {
    record: SAVE_METHODS | %i[ delete destroy destroy! touch ],
    relation: %i[ delete_all destroy_all touch_all ]
  }

  SQL_FINDERS = %i[ async_count_by_sql async_find_by_sql count_by_sql find_by_sql ]

  QUERIES = %i[
    any? async_average async_count async_ids async_maximum async_minimum async_pick
    async_pluck async_sum average blank? calculate count each empty? exists? ids include?
    length load load_async many? maximum minimum none? one? pick pluck present? size sum to_a to_ary
  ] | SQL_FINDERS | POSITIONAL_FINDERS | RECORD_LOOKUPS | BATCH_METHODS

  SECURE_ATTRIBUTE_MACROS = %i[ has_secure_password has_secure_token ]

  ASSOCIATION_KINDS = {
    belongs_to: :record,
    has_one: :record,
    has_many: :collection,
    has_and_belongs_to_many: :collection,
    has_one_attached: :attachment,
    has_many_attached: :attachment
  }
  ASSOCIATION_MACROS = ASSOCIATION_KINDS.keys + %i[ delegated_type has_rich_text accepts_nested_attributes_for ]
  COLLECTION_WRITES = %i[ << append clear concat push replace ]
  ATTACHMENT_WRITES = %i[ attach detach purge purge_later ]
  ASSOCIATION_WRITES = COLLECTION_WRITES | ATTACHMENT_WRITES
end
