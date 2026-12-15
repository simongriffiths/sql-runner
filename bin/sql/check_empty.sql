declare
    l_count pls_integer;
begin
    select count(*) into l_count from user_objects;
    if l_count > 0 then
        raise_application_error(-20993, 'Schema ' || user || ' holds ' || l_count || ' object(s)');
    end if;
end;
/
