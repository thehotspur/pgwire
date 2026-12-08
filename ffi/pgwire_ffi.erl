%% SPDX-License-Identifier: Apache-2.0

-module(pgwire_ffi).
-export([start_pool/6, close/1, query/3, transaction/2, savepoint/2]).

-define(POOL, pgwire_pool).
-define(TRANSACTION, {?MODULE, transaction}).

start_pool(Host, Port, User, Password, Database, Size) when Size > 0 ->
    Config = #{host => binary_to_list(Host), port => Port,
               user => binary_to_list(User), password => binary_to_list(Password),
               database => binary_to_list(Database), pool_size => Size},
    try
        {ok, _} = application:ensure_all_started(pgo),
        case pgo:start_pool(?POOL, Config) of
            {ok, Pool} ->
                case query(Pool, <<"SELECT 1">>, []) of
                    {ok, _} -> {ok, Pool};
                    {error, _} -> close(Pool), {error, <<"Could not connect to PostgreSQL">>}
                end;
            {error, {already_started, _}} -> {error, <<"The PostgreSQL pool is already running">>};
            {error, _} -> {error, <<"Could not start the PostgreSQL pool">>}
        end
    catch _:_ -> {error, <<"Could not start the PostgreSQL pool">>}
    end;
start_pool(_, _, _, _, _, _) ->
    {error, <<"The PostgreSQL pool size must be positive">>}.

close(Pool) ->
    _ = supervisor:terminate_child(pgo_sup, Pool),
    nil.

query(Pool, Sql, Parameters) ->
    try
        case whereis(?POOL) of
            Pool ->
                Values = [parameter(Parameter) || Parameter <- Parameters],
                case pgo:query(Sql, Values, query_options()) of
                    #{num_rows := Count, rows := Rows} -> {ok, {rows(Rows), Count, none}};
                    {error, Reason} -> {error, query_failure(Reason)};
                    _ -> {error, <<"The PostgreSQL statement failed">>}
                end;
            _ -> {error, <<"database unavailable">>}
        end
    catch error:unsupported_column_type -> {error, <<"row decoding failed">>};
          _:_ -> {error, <<"Could not execute the PostgreSQL statement">>}
    end.

%% Retain the category only. Native fields can contain SQL and bound values.
query_failure({pgsql_error, #{code := <<"42P01">>}}) -> <<"missing table">>;
query_failure({pgsql_error, #{code := <<"42703">>}}) -> <<"missing column">>;
query_failure({pgsql_error, #{code := <<"42601">>}}) -> <<"invalid SQL">>;
query_failure({pgsql_error, #{code := <<"23", _/binary>>}}) -> <<"constraint violation">>;
query_failure({pgsql_error, #{code := <<"08", _/binary>>}}) -> <<"database unavailable">>;
query_failure(timeout) -> <<"database unavailable">>;
query_failure(client_timeout) -> <<"database unavailable">>;
query_failure(noproc) -> <<"database unavailable">>;
query_failure(_) -> <<"The PostgreSQL statement failed">>.

%% PGO rolls back when its callback raises. Translate Pooka Error results
%% into a private throw so an ordinary Error rolls back too.
transaction(Pool, Run) ->
    case get(?TRANSACTION) of
        undefined ->
            put(?TRANSACTION, true),
            try
                Pool = whereis(?POOL),
                case pgo:transaction(?POOL, fun() ->
                    case Run() of
                        {error, _} = Failure -> throw({?TRANSACTION, Failure});
                        {ok, _} = Success -> Success
                    end
                end, query_options()) of
                    {ok, _} = Success -> Success;
                    {error, _} -> {error, <<"Could not start the PostgreSQL transaction">>}
                end
            catch
                throw:{?TRANSACTION, Failure} -> Failure;
                _:_ -> {error, <<"The PostgreSQL transaction failed">>}
            after
                erase(?TRANSACTION)
            end;
        _ -> {error, <<"Nested PostgreSQL transactions are unavailable">>}
    end.

%% Savepoints use the same PGO checkout as the active transaction. Generate
%% the identifier internally so no application data becomes SQL syntax.
savepoint(Pool, Run) ->
    case get(?TRANSACTION) =:= true andalso whereis(?POOL) =:= Pool of
        false -> {error, <<"A savepoint requires an active PostgreSQL transaction">>};
        true ->
            Name = <<"pgwire_", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
            case query(Pool, <<"SAVEPOINT ", Name/binary>>, []) of
                {ok, _} -> run_savepoint(Pool, Name, Run);
                Error -> Error
            end
    end.

run_savepoint(Pool, Name, Run) ->
    try Run() of
        {ok, _} = Success ->
            release_savepoint(Pool, Name),
            Success;
        {error, _} = Failure ->
            rollback_savepoint(Pool, Name),
            Failure
    catch Class:Reason:Stack ->
        rollback_savepoint(Pool, Name),
        erlang:raise(Class, Reason, Stack)
    end.

rollback_savepoint(Pool, Name) ->
    case query(Pool, <<"ROLLBACK TO SAVEPOINT ", Name/binary>>, []) of
        {ok, _} -> release_savepoint(Pool, Name);
        _ -> throw({?TRANSACTION, {error, <<"Could not roll back the PostgreSQL savepoint">>}})
    end.

release_savepoint(Pool, Name) ->
    case query(Pool, <<"RELEASE SAVEPOINT ", Name/binary>>, []) of
        {ok, _} -> ok;
        _ -> throw({?TRANSACTION, {error, <<"Could not release the PostgreSQL savepoint">>}})
    end.

query_options() ->
    #{pool => ?POOL, pool_options => [{timeout, 5000}]}.

parameter({0, _, _, _, _}) -> null;
parameter({1, Value, _, _, _}) -> Value;
parameter({2, _, Value, _, _}) -> Value;
parameter({3, _, _, Value, _}) -> Value;
parameter({4, _, _, _, Value}) -> Value.

rows(Rows) ->
    [[value(Value) || Value <- row(Row)] || Row <- Rows].

row(Row) when is_tuple(Row) -> tuple_to_list(Row);
row(Row) -> Row.

value(null) -> {0, 0, 0.0, <<>>, false};
value(Value) when is_integer(Value) -> {1, Value, 0.0, <<>>, false};
value(Value) when is_float(Value) -> {2, 0, Value, <<>>, false};
value(Value) when is_binary(Value) -> {3, 0, 0.0, Value, false};
value(Value) when is_boolean(Value) -> {4, 0, 0.0, <<>>, Value};
value(_) -> error(unsupported_column_type).
