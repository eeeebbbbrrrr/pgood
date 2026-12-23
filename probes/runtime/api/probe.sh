# proves: RUNTIME-P10: the API shapes of 02 sections 3, 5, 6 and 7 compile, their tests run without a server, and misuse is refused
# needs: blood
runs "P10: the API compiles" blood check .
blood test . > out 2>&1; is "P10: its tests pass" 0 $?; note "$(grep -iE 'pass' out | tail -1)"
no() { cp "reject/$1.blood" src/; rejects "$2" "$3" blood check .; rm "src/$1.blood"; }
no escape        "text made in a child context cannot leave with_child"  view_escapes
no after_reset   "text cannot be used after its context was reset"       live_view
no after_method_reset "nor when a method did the reset"               live_view
no after_delete  "a context cannot be deleted while text in it is in use" live_view
cp after_weak_reset.blood src/; runs "control: a reset that hands on only the address ends no borrow" blood check .; rm src/after_weak_reset.blood
no guard         "a guard on a catch-all arm"                            unsupported_pattern
no closure_error "a closure that names a concrete error type"            syntax_error
no no_aborted_arm "a catch that names bad rows and says nothing about a cancel" non_exhaustive_match
no catch_all_e   "a catch-all that looks at the error"                     dot_call     
no linear_error  "an error type that cannot be dropped"                  invalid_error_type
cp drops_all.blood src/; runs "control: only a bare _ drops a cancel" blood check .; rm src/drops_all.blood
cp linear_result.blood src/; runs "a result can hold an error that cannot be dropped" blood check .; rm src/linear_result.blood
no linear_dropped "dropping that one"                                    linear_not_consumed
no linear_catch  "but catch does not see it"                             unreachable_catch_arm
no callback_spi  "a subtransaction in a callback"                        service_wiring
no keep_after_set   "a kept value cannot be used after it was replaced"     live_view
no keep_text_stored "nor stored in parked state"                            type_argument
no keep_stored      "nor can the handle that lends it"                      type_argument
no keep_escape      "the handle's value cannot outlive the context of the block" view_escapes
no keep_forged      "an extension cannot make a handle"                     privacy_violation
