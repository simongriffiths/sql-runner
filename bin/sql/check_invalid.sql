set define on verify off termout off
column 1 new_value 1
select '' "1" from dual where rownum = 0;
set termout on
set serveroutput on
declare
    l_mode  varchar2(4) := case upper('&1') when 'WARN' then 'WARN' else 'FAIL' end;
    l_count pls_integer := 0;
    l_name  varchar2(300);
begin
    if l_mode = 'WARN' then :invalid_before := '|'; end if;
    for o in (select object_type, object_name from user_objects
              where status = 'INVALID' order by 1, 2) loop
        l_count := l_count + 1;
        l_name  := o.object_type || ' ' || o.object_name;
        if l_mode = 'WARN' then
            if lengthb(:invalid_before) + lengthb(l_name) < 4000 then
                :invalid_before := :invalid_before || l_name || '|';
            end if;
            dbms_output.put_line('[WARN] INVALID BEFORE RUN ' || l_name);
        else
            dbms_output.put_line('[ERROR] INVALID ' || l_name
                || case when instr(:invalid_before, '|' || l_name || '|') > 0
                        then ' (already invalid before the run)' end);
        end if;
        for e in (select line, position, text from user_errors
                  where type = o.object_type and name = o.object_name order by sequence) loop
            dbms_output.put_line('    ' || e.line || '/' || e.position || ' ' || e.text);
        end loop;
    end loop;
    if l_mode = 'FAIL' and l_count > 0 then
        raise_application_error(-20990, l_count || ' invalid object(s)');
    end if;
end;
/
set serveroutput off
undefine 1
set define off verify on
