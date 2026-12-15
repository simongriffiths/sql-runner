set define on verify off
declare
    l_valid pls_integer;
begin
    select count(*) into l_valid from user_objects
    where object_type = upper('&1') and object_name = upper('&2') and status = 'VALID';
    if l_valid = 0 then
        raise_application_error(-20991, '&1 &2 does not exist or is invalid');
    end if;
end;
/
set define off verify on
