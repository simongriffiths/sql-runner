set serveroutput on
declare
    l_count pls_integer := 0;
begin
    for o in (select object_type, object_name from user_objects where status = 'INVALID' order by 1, 2) loop
        l_count := l_count + 1;
        dbms_output.put_line('[ERROR] INVALID ' || o.object_type || ' ' || o.object_name);
        for e in (select line, position, text from user_errors
                  where type = o.object_type and name = o.object_name order by sequence) loop
            dbms_output.put_line('    ' || e.line || '/' || e.position || ' ' || e.text);
        end loop;
    end loop;
    if l_count > 0 then
        raise_application_error(-20990, l_count || ' invalid object(s)');
    end if;
end;
/
set serveroutput off
