! zfls dap on LFortran's program (tests/dap_lfortran.zig): a breakpoint on
! each line marked "stop", a statement to which LFortran 0.69's -g gives no
! line of its own (#1002), binds, and the program stops there.
program control
  implicit none
  integer :: i, n, m
  character(len=8) :: s
  s = '3'
  m = 0
  read (s, *) n                      ! stop
  if (n > 5) then                    ! stop
    m = 1
  else if (n > 1) then               ! stop
    m = 2
  end if
  do i = 1, n
    if (i == 1) then
      cycle                          ! stop
    end if
    if (i == 3) then
      exit                           ! stop
    end if
    m = m + i
  end do
  do while (m > 2)                   ! stop
    m = m - 1
  end do
  select case (n)                    ! stop
  case (1)                           ! stop
    m = 7
  case (3)                           ! stop
    m = 8
  case default
    m = 9
  end select
  call bump(m)
  call twice(m)
  print *, m
contains
  subroutine bump(x)
    integer, intent(inout) :: x
    if (x > 0) then
      x = x + 1
      return                         ! stop
    end if
    x = 0
  end subroutine
  subroutine twice(x)
    integer, intent(inout) :: x
    x = 2 * x
    return                           ! stop
  end subroutine
end program
