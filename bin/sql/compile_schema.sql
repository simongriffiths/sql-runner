declare
    l_invalid pls_integer;
begin
    select count(*) into l_invalid from user_objects where status = 'INVALID';
    if l_invalid > 0 then
        dbms_utility.compile_schema(user, compile_all => false);
    end if;
end;
/
